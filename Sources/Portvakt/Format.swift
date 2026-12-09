import Foundation

nonisolated enum Format {
    static func age(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: "nyss"
        case ..<3_600: "\(Int(seconds / 60)) min"
        case ..<86_400: "\(Int(seconds / 3_600)) h"
        default: "\(Int(seconds / 86_400)) d"
        }
    }

    static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }

    /// `~` for the home folder, and a short name for Claude's scratchpad folders.
    static func abbreviate(_ path: String) -> String {
        if path.hasPrefix("/private/tmp/claude-") || path.hasPrefix("/tmp/claude-"),
           let scratchpad = path.range(of: "/scratchpad") {
            return "Claude-scratchpad" + path[scratchpad.upperBound...]
        }
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Who started it. The Claude session's folder is named only when it differs from the group's.
    static func origin(_ origin: Origin, groupPath: String? = nil) -> String {
        switch origin {
        case .claude(let session):
            if let groupPath, session.directory == groupPath { return "Claude" }
            return "Claude · \(ProcessTree.displayName(of: session.directory))"
        case .claudeClosed:
            return "Claude, sessionen är stängd"
        case .orphan:
            return "föräldralös"
        case .terminal(let host):
            return host
        }
    }

    static func originDetail(_ origin: Origin, now: Date) -> String {
        switch origin {
        case .claude(let session):
            "Startad av Claude-sessionen i \(abbreviate(session.directory)), som har varit öppen i \(age(now.timeIntervalSince(session.start)))."
        case .claudeClosed:
            "Startad av en Claude-session som har stängts."
        case .orphan:
            "Processen som startade den finns inte längre."
        case .terminal(let host):
            "Startad från \(host)."
        }
    }
}

extension ProcessTree {
    /// The same naming as project groups, for a session's folder.
    nonisolated static func displayName(of path: String) -> String {
        Classifier.displayName(of: path)
    }
}
