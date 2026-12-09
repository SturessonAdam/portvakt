import Darwin

/// Stops process trees: SIGTERM first, then SIGKILL for whatever is still alive after a grace period.
/// Hung dev servers often ignore SIGTERM, so the second step matters.
nonisolated enum Terminator {
    struct Outcome: Sendable {
        let signalled: Int
        let forced: Int
        let survivors: Int
    }

    @concurrent
    static func stop(_ members: [ProcessStamp], grace: Duration = .seconds(3)) async -> Outcome {
        let ownPID = getpid()
        let targets = members.filter { $0.pid > 1 && $0.pid != ownPID && ProcessReader.isAlive($0) }
        for target in targets { kill(target.pid, SIGTERM) }

        let stubborn = await survivors(of: targets, within: grace)
        for target in stubborn { kill(target.pid, SIGKILL) }
        let remaining = stubborn.isEmpty ? [] : await survivors(of: stubborn, within: .seconds(1))

        return Outcome(signalled: targets.count, forced: stubborn.count, survivors: remaining.count)
    }

    private static func survivors(of stamps: [ProcessStamp], within limit: Duration) async -> [ProcessStamp] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        var alive = stamps.filter(ProcessReader.isAlive)
        while !alive.isEmpty, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            alive = alive.filter(ProcessReader.isAlive)
        }
        return alive
    }
}
