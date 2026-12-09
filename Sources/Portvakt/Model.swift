import AppKit
import Observation
import ServiceManagement

@Observable
final class PortvaktModel {
    private(set) var overview: Overview
    private(set) var stopping: Set<pid_t> = []
    private(set) var launchAtLogin = false
    private(set) var notice: String?

    @ObservationIgnored private var refreshLoop: Task<Void, Never>?

    static let refreshInterval: Duration = .seconds(15)

    /// A live model that refreshes on a timer. Passing an overview gives a fixed one, used for rendering.
    init(overview: Overview? = nil) {
        self.overview = overview ?? .empty
        guard overview == nil else { return }
        if Bundle.main.bundleIdentifier != nil { registerLoginItemOnFirstLaunch() }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    func refresh() async {
        overview = await Scanner.scan()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func stop(_ task: DevTask) { stop([task]) }
    func stop(_ group: ProjectGroup) { stop(group.tasks) }

    /// Stops several trees in one pass, so a Claude session that owns several of them hears about it once.
    private func stop(_ tasks: [DevTask]) {
        let ids = Set(tasks.map(\.id))
        guard !ids.isEmpty, stopping.isDisjoint(with: ids) else { return }
        stopping.formUnion(ids)
        Task {
            let outcome = await Terminator.stop(tasks.flatMap(\.members))
            stopping.subtract(ids)
            notice = outcome.survivors > 0 ? "\(outcome.survivors) processer gick inte att stänga." : nil
            await refresh()
        }
    }

    func open(port: Int) {
        guard let url = URL(string: "http://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    func reveal(_ directory: String) {
        guard !directory.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: directory, isDirectory: true))
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            notice = nil
        } catch {
            notice = "Inloggningsobjektet gick inte att ändra: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Turns on launch at login the first time the app runs. If it fails, the next launch tries again;
    /// once it has worked, the checkbox is the user's to change.
    private func registerLoginItemOnFirstLaunch() {
        let key = "registeredLoginItem"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        setLaunchAtLogin(true)
        let status = SMAppService.mainApp.status
        if status == .enabled || status == .requiresApproval {
            UserDefaults.standard.set(true, forKey: key)
        }
    }
}

/// Reads and classifies the process table off the main thread.
nonisolated enum Scanner {
    @concurrent
    static func scan() async -> Overview {
        Classifier.overview(of: ProcessReader.snapshot())
    }
}
