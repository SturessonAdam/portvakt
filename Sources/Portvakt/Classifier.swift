import Darwin
import Foundation

// MARK: - What the app shows

/// An open Claude Code session (the `claude` process itself).
nonisolated struct ClaudeSession: Sendable, Hashable, Identifiable {
    let pid: pid_t
    let directory: String
    let start: Date
    /// The session plus everything below it: MCP servers, shells, dev servers.
    let residentBytes: UInt64

    var id: pid_t { pid }
}

/// Who started a task, as far as the process tree can tell.
nonisolated enum Origin: Sendable, Hashable {
    /// Started through a Claude Code session's Bash tool. The session is still open.
    case claude(ClaudeSession)
    /// Started through Claude's Bash tool by a session that has since closed.
    case claudeClosed
    /// The parent is gone and launchd adopted the process.
    case orphan
    /// Started from an interactive shell or a process manager such as mprocs.
    case terminal(String)
}

/// One running thing: a process tree with a single root.
nonisolated struct DevTask: Sendable, Hashable, Identifiable {
    let root: ProcessStamp
    /// The root and all its descendants, root first.
    let members: [ProcessStamp]
    let title: String
    let command: String
    let ports: [Int]
    let directory: String
    let start: Date
    let residentBytes: UInt64
    let origin: Origin

    var id: pid_t { root.pid }

    var isFromClaude: Bool {
        switch origin {
        case .claude, .claudeClosed: true
        case .orphan, .terminal: false
        }
    }

    /// Claude's leftovers and orphans: the things nobody is likely watching. Counted in the menu bar.
    var needsAttention: Bool {
        if case .terminal = origin { return false }
        return true
    }
}

nonisolated struct ProjectGroup: Sendable, Identifiable {
    let path: String
    let name: String
    let tasks: [DevTask]

    var id: String { path }
}

nonisolated struct Overview: Sendable {
    let takenAt: Date
    let groups: [ProjectGroup]
    let sessions: [ClaudeSession]

    static let empty = Overview(takenAt: .now, groups: [], sessions: [])

    var tasks: [DevTask] { groups.flatMap(\.tasks) }
    var attentionCount: Int { tasks.count(where: \.needsAttention) }
}

// MARK: - Classification

nonisolated enum Classifier {
    /// Claude tasks without a port appear only after this long, so quick commands don't flicker past.
    static let quietTaskMinimumAge: TimeInterval = 20

    static func overview(of snapshot: ProcessSnapshot, protecting ownPID: pid_t = getpid()) -> Overview {
        let tree = ProcessTree(snapshot)
        let protected = tree.ancestry(of: ownPID)
        var tasks: [DevTask] = []
        var visitedRoots = Set<pid_t>()

        for pid in snapshot.processes.keys.sorted() {
            guard let record = snapshot.processes[pid], tree.boundary(at: record) == nil else { continue }
            let (root, boundary) = tree.climb(from: pid)
            guard visitedRoots.insert(root).inserted else { continue }
            let members = tree.descendants(of: root)
            guard protected.isDisjoint(with: members),
                  let origin = tree.origin(root: root, boundary: boundary, members: members),
                  let task = tree.task(root: root, members: members, origin: origin)
            else { continue }
            tasks.append(task)
        }

        var projectRoots: [String: String] = [:]
        let grouped = Dictionary(grouping: tasks) { task in
            if let known = projectRoots[task.directory] { return known }
            let root = projectRoot(of: task.directory)
            projectRoots[task.directory] = root
            return root
        }
        let groups = grouped
            .map { path, tasks in
                ProjectGroup(path: path, name: displayName(of: path), tasks: tasks.sorted { $0.start < $1.start })
            }
            .sorted { lhs, rhs in
                let left = lhs.tasks.contains(where: \.needsAttention)
                let right = rhs.tasks.contains(where: \.needsAttention)
                if left != right { return left }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        let sessions = tree.sessions.values.sorted { $0.start < $1.start }
        return Overview(takenAt: snapshot.takenAt, groups: groups, sessions: sessions)
    }

    /// The nearest enclosing git repo or worktree, or the directory itself.
    static func projectRoot(of directory: String) -> String {
        guard !directory.isEmpty else { return directory }
        let home = NSHomeDirectory()
        var path = directory
        while !path.isEmpty, path != "/", path != home {
            if FileManager.default.fileExists(atPath: path + "/.git") { return path }
            path = (path as NSString).deletingLastPathComponent
        }
        return directory
    }

    /// "repo › worktree" for herdr and Claude worktrees, otherwise the folder name.
    static func displayName(of path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        if let index = parts.lastIndex(of: "worktrees"), index >= 1, index + 1 < parts.count {
            if parts[index - 1] == ".herdr", index + 2 < parts.count {
                return "\(parts[index + 1]) › \(parts[index + 2])"
            }
            if parts[index - 1] == ".claude", index >= 2 {
                return "\(parts[index - 2]) › \(parts[index + 1])"
            }
        }
        return parts.last ?? path
    }
}

// MARK: - Process tree

/// Queries over one snapshot: where a process tree starts, what stops the climb, and who owns it.
nonisolated struct ProcessTree {
    enum Boundary {
        /// The parent is a Claude Code session.
        case claude(pid_t)
        /// The parent is launchd: the process was detached or orphaned.
        case launchd
        /// The parent is an interactive shell or a process manager.
        case terminal(String)
        /// The parent is a GUI app (an app's own helpers).
        case app
        /// The parent belongs to another user (for example `login`).
        case foreign
    }

    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "xonsh", "elvish"]
    static let processManagers: Set<String> = ["mprocs", "tmux", "screen", "zellij", "herdr", "overmind", "foreman", "honcho"]
    static let runtimes: Set<String> = [
        "node", "bun", "deno", "dotnet", "workerd", "esbuild", "ruby", "php", "java", "go",
        "uvicorn", "gunicorn", "hugo", "caddy", "wrangler", "vite", "npm", "npx", "yarn", "bunx",
    ]

    let snapshot: ProcessSnapshot
    let claudePIDs: Set<pid_t>
    let sessions: [pid_t: ClaudeSession]

    init(_ snapshot: ProcessSnapshot) {
        self.snapshot = snapshot
        let claude = Set(snapshot.processes.values.filter(Self.isClaude).map(\.pid))
        var sessions: [pid_t: ClaudeSession] = [:]
        for pid in claude {
            guard let record = snapshot.processes[pid] else { continue }
            sessions[pid] = ClaudeSession(
                pid: pid,
                directory: snapshot.workingDirectories[pid] ?? "",
                start: record.start,
                residentBytes: Self.subtreeBytes(from: pid, in: snapshot)
            )
        }
        self.claudePIDs = claude
        self.sessions = sessions
    }

    // MARK: Walking the tree

    /// The process and its ancestors, up to (not including) launchd.
    func ancestry(of pid: pid_t) -> Set<pid_t> {
        var result = Set<pid_t>()
        var current = pid
        while current > 1, result.insert(current).inserted, let record = snapshot.processes[current] {
            current = record.ppid
        }
        return result
    }

    /// The root first, then its descendants breadth-first. Never descends into a Claude session.
    func descendants(of root: pid_t) -> [pid_t] {
        var result = [root]
        var index = 0
        while index < result.count {
            for child in snapshot.children[result[index]] ?? [] where !claudePIDs.contains(child) {
                result.append(child)
            }
            index += 1
        }
        return result
    }

    /// Climbs from a process to the topmost ancestor below a boundary. That ancestor is the task's root.
    func climb(from pid: pid_t) -> (root: pid_t, boundary: Boundary) {
        if let owned = claudeOwnership(of: pid) { return owned }
        var current = pid
        for _ in 0..<64 {
            guard let record = snapshot.processes[current] else { break }
            let parentPID = record.ppid
            if parentPID <= 1 { return (current, .launchd) }
            guard let parent = snapshot.processes[parentPID] else { return (current, .foreign) }
            if let boundary = boundary(at: parent) { return (current, boundary) }
            current = parentPID
        }
        return (current, .foreign)
    }

    /// When a Claude session is an ancestor, the task is the session's direct child on the way up,
    /// whatever shells sit in between. Claude often runs `bash script.sh`, and that inner bash
    /// would otherwise look like an interactive terminal and split the tree in two.
    private func claudeOwnership(of pid: pid_t) -> (root: pid_t, boundary: Boundary)? {
        var current = pid
        for _ in 0..<64 {
            guard let record = snapshot.processes[current], record.ppid > 1 else { return nil }
            if claudePIDs.contains(record.ppid) { return (current, .claude(record.ppid)) }
            current = record.ppid
        }
        return nil
    }

    /// Non-nil when climbing must stop below this process.
    func boundary(at record: ProcessRecord) -> Boundary? {
        if claudePIDs.contains(record.pid) { return .claude(record.pid) }
        if Self.isInteractiveShell(record) { return .terminal("terminal") }
        if Self.processManagers.contains(record.executable.lowercased()) { return .terminal(record.executable) }
        if Self.isInsideApp(record), !Self.isAutomationBrowser(record) { return .app }
        return nil
    }

    // MARK: Deciding what to list

    func origin(root: pid_t, boundary: Boundary, members: [pid_t]) -> Origin? {
        guard let record = snapshot.processes[root] else { return nil }
        switch boundary {
        case .claude(let sessionPID):
            // Direct children of a session that aren't Bash-tool shells are MCP servers and the like.
            guard Self.isBashToolShell(record), let session = sessions[sessionPID] else { return nil }
            return .claude(session)
        case .launchd:
            if Self.isClaudeBashToolShell(record) { return .claudeClosed }
            // launchd's agents run in "/" and toolchains in their own folders; a leftover keeps the
            // project or temp folder it was started in.
            guard Self.isWorkFolder(snapshot.workingDirectories[root] ?? "") else { return nil }
            if Self.isAutomationBrowser(record) { return .orphan }
            let hasRuntime = members.contains { snapshot.processes[$0].map(Self.isRuntime) ?? false }
            guard !Self.isInsideApp(record), !Self.isBuildServer(record), hasRuntime else { return nil }
            return .orphan
        case .terminal(let host):
            let listens = members.contains { snapshot.listeningPorts[$0] != nil }
            guard !Self.isInsideApp(record), listens else { return nil }
            return .terminal(host)
        case .app, .foreign:
            return nil
        }
    }

    func task(root: pid_t, members: [pid_t], origin: Origin) -> DevTask? {
        guard let record = snapshot.processes[root] else { return nil }
        let ports = Set(members.flatMap { snapshot.listeningPorts[$0] ?? [] }).sorted()
        if ports.isEmpty, case .claude = origin,
           snapshot.takenAt.timeIntervalSince(record.start) < Classifier.quietTaskMinimumAge {
            return nil
        }
        // The folder of the process that listens, else of the deepest one: Claude often `cd`s inside the command.
        let main = members.first { snapshot.listeningPorts[$0] != nil } ?? members.last ?? root
        let directory = snapshot.workingDirectories[main] ?? snapshot.workingDirectories[root] ?? ""
        let (title, command) = Self.describe(record)
        return DevTask(
            root: record.stamp,
            members: members.compactMap { snapshot.processes[$0]?.stamp },
            title: title,
            command: command,
            ports: ports,
            directory: directory,
            start: record.start,
            residentBytes: members.reduce(0) { $0 + (snapshot.processes[$1]?.residentBytes ?? 0) },
            origin: origin
        )
    }

    // MARK: Describing a task

    static func describe(_ root: ProcessRecord) -> (title: String, command: String) {
        if isBashToolShell(root), let command = bashToolCommand(root) {
            return (tidy(command), command)
        }
        let full = root.arguments.joined(separator: " ")
        if isAutomationBrowser(root) {
            let app = root.path.components(separatedBy: ".app/").first.map { ($0 as NSString).lastPathComponent }
            let mode = root.arguments.contains { $0.hasPrefix("--headless") } ? "headless" : "fjärrstyrd"
            return ("\(app ?? root.executable) (\(mode))", full)
        }
        return (summarize(root.arguments, fallback: root.executable), full.isEmpty ? root.executable : full)
    }

    /// The command Claude asked its Bash tool to run, unwrapped from the `eval '…'` the tool adds.
    /// Some Claude versions start the shell as `zsh -c -l <script>`, so the script isn't always right after `-c`.
    static func bashToolCommand(_ record: ProcessRecord) -> String? {
        guard let flag = record.arguments.firstIndex(of: "-c") else { return nil }
        let rest = record.arguments[(flag + 1)...]
        guard let script = rest.first(where: { $0.contains("eval '") }) ?? rest.first(where: { !$0.hasPrefix("-") })
        else { return nil }
        guard let start = script.range(of: "eval '") else { return script }
        var result = ""
        var index = start.upperBound
        while index < script.endIndex {
            if script[index...].hasPrefix("'\\''") {
                result.append("'")
                index = script.index(index, offsetBy: 4)
            } else if script[index] == "'" {
                break
            } else {
                result.append(script[index])
                index = script.index(after: index)
            }
        }
        return result
    }

    /// Shortens a shell command for display: drops leading setup steps (`cd`, `mkdir`, `export` …)
    /// and redirections, and shortens paths.
    static func tidy(_ command: String) -> String {
        var text = command
        while let match = text.firstMatch(of: /^\s*(?:cd|mkdir|export|source|set|unset)\b[^&;|]*(?:&&|;)\s*/) {
            text.removeSubrange(match.range)
        }
        text.replace(/\/(?:private\/)?tmp\/claude-\d+\/[^\/\s]+\/[^\/\s]+\/scratchpad\//, with: "scratchpad/")
        text = text.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        text.replace(/\s*\d*>&\d+/, with: "")
        text.replace(/\s*&>>?\s*(?:"[^"]*"|\S+)/, with: "")
        text.replace(/\s*\d*>>?\|?\s*(?:"[^"]*"|\S+)/, with: "")
        text.replace(/\s*<\s*\/dev\/null/, with: "")
        text.replace(/\s*&\s*$/, with: "")
        text.replace(/\s+/, with: " ")
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? command : trimmed
    }

    /// `node /…/node_modules/.bin/astro dev` → `astro dev`; other absolute paths shrink to their file name.
    static func summarize(_ arguments: [String], fallback: String) -> String {
        var parts = arguments.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return fallback }
        parts[0] = (parts[0] as NSString).lastPathComponent
        if ["node", "bun", "deno"].contains(parts[0]), parts.count > 1, parts[1].hasPrefix("/") {
            parts.removeFirst()
        }
        return parts.map { $0.hasPrefix("/") ? ($0 as NSString).lastPathComponent : $0 }.joined(separator: " ")
    }

    // MARK: Recognising processes

    static func isClaude(_ record: ProcessRecord) -> Bool {
        if record.path.contains("/claude/versions/") || record.executable == "claude" { return true }
        if let first = record.arguments.first, (first as NSString).lastPathComponent == "claude" { return true }
        return record.executable == "node"
            && record.arguments.dropFirst().first?.contains("@anthropic-ai/claude-code") == true
    }

    static func shellName(_ record: ProcessRecord) -> String? {
        let first = record.arguments.first.map { ($0 as NSString).lastPathComponent } ?? record.executable
        let bare = first.hasPrefix("-") ? String(first.dropFirst()) : first
        if shells.contains(bare) { return bare }
        return shells.contains(record.executable) ? record.executable : nil
    }

    static func isInteractiveShell(_ record: ProcessRecord) -> Bool {
        shellName(record) != nil && !record.arguments.dropFirst().contains("-c")
    }

    /// A shell running a command string, which is how Claude Code's Bash tool runs everything.
    static func isBashToolShell(_ record: ProcessRecord) -> Bool {
        shellName(record) != nil && record.arguments.dropFirst().contains("-c")
    }

    /// A shell that is unmistakably Claude's Bash tool: it sources Claude's shell snapshot, or it
    /// records its folder afterwards in Claude's `claude-XXXX-cwd` file (older versions).
    static func isClaudeBashToolShell(_ record: ProcessRecord) -> Bool {
        guard isBashToolShell(record) else { return false }
        return record.arguments.contains { argument in
            argument.contains("/.claude/shell-snapshots/")
                || (argument.contains("eval '") && argument.contains(/claude-[0-9a-f]+-cwd/))
        }
    }

    /// Whether the executable lives in an app bundle. Python's `Python.framework/…/Python.app` doesn't
    /// count: the outermost bundle there is a framework, and that's a runtime, not an app.
    static func isInsideApp(_ record: ProcessRecord) -> Bool {
        guard let app = record.path.range(of: ".app/Contents/") else { return false }
        if let framework = record.path.range(of: ".framework/"), framework.lowerBound < app.lowerBound {
            return false
        }
        return true
    }

    /// A folder below home (not home itself) or a temp folder: where projects and leftovers live.
    static func isWorkFolder(_ directory: String) -> Bool {
        let home = NSHomeDirectory()
        let places = [home + "/", "/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/", "/Volumes/"]
        return places.contains { directory.hasPrefix($0) }
    }

    /// Compiler servers that .NET keeps alive on purpose and that exit on their own when idle.
    static func isBuildServer(_ record: ProcessRecord) -> Bool {
        record.arguments.contains { argument in
            argument.contains("nodeReuse:true") || argument.hasSuffix("VBCSCompiler.dll") || argument.hasSuffix("rzc.dll")
        }
    }

    /// A browser started for automation (headless, or remote-debugged with a throwaway profile).
    static func isAutomationBrowser(_ record: ProcessRecord) -> Bool {
        guard isInsideApp(record) else { return false }
        let arguments = record.arguments
        if arguments.contains(where: { $0.hasPrefix("--type=") }) { return false }  // a helper, not the browser
        if arguments.contains(where: { $0.hasPrefix("--headless") }) { return true }
        guard arguments.contains(where: { $0.hasPrefix("--remote-debugging-port") }) else { return false }
        let throwawayProfiles = ["/tmp/", "/private/tmp/", "/var/folders/", "chrome-devtools-mcp", "puppeteer", "playwright"]
        return arguments.contains { argument in
            argument.hasPrefix("--user-data-dir=") && throwawayProfiles.contains { argument.contains($0) }
        }
    }

    static func isRuntime(_ record: ProcessRecord) -> Bool {
        let name = record.executable.lowercased()
        return runtimes.contains(name) || name.hasPrefix("python") || name.hasPrefix("pnpm")
    }

    private static func subtreeBytes(from root: pid_t, in snapshot: ProcessSnapshot) -> UInt64 {
        var total: UInt64 = 0
        var queue = [root]
        var index = 0
        while index < queue.count {
            let pid = queue[index]
            total += snapshot.processes[pid]?.residentBytes ?? 0
            queue.append(contentsOf: snapshot.children[pid] ?? [])
            index += 1
        }
        return total
    }
}
