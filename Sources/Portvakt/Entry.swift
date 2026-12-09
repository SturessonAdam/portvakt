import AppKit
import ServiceManagement
import SwiftUI

@main
struct Entry {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--dump") {
            CLI.dump()
        } else if let path = value(after: "--render", in: arguments) {
            CLI.render(to: path)
        } else if let pid = value(after: "--stop", in: arguments).flatMap({ pid_t($0) }) {
            CLI.stop(root: pid)
        } else if arguments.contains("--login-status") {
            print(SMAppService.mainApp.status.rawValue)
        } else {
            PortvaktApp.main()
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

struct PortvaktApp: App {
    @State private var model = PortvaktModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            MenuBarLabel(count: model.overview.attentionCount)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Command-line modes for checking the classifier and the stop path without opening the panel.
enum CLI {
    static func dump() {
        let clock = ContinuousClock()
        let started = clock.now
        let snapshot = ProcessReader.snapshot()
        let read = clock.now
        let overview = Classifier.overview(of: snapshot)
        let classified = clock.now
        let now = overview.takenAt

        for group in overview.groups {
            print("== \(group.name)   (\(Format.abbreviate(group.path)))")
            for task in group.tasks {
                let ports = task.ports.isEmpty ? "ingen port" : task.ports.map(String.init).joined(separator: ",")
                print("   [\(task.root.pid)] \(task.title)")
                print("       \(ports) · \(Format.age(now.timeIntervalSince(task.start))) · \(Format.memory(task.residentBytes)) · \(task.members.count) proc · \(Format.origin(task.origin)) · \(Format.abbreviate(task.directory))")
            }
        }
        print("== \(overview.sessions.count) Claude-sessioner")
        for session in overview.sessions {
            print("   [\(session.pid)] \(Format.abbreviate(session.directory)) · \(Format.age(now.timeIntervalSince(session.start))) · \(Format.memory(session.residentBytes))")
        }
        print("menyraden visar \(overview.attentionCount) · \(snapshot.processes.count) processer · läsning \(read - started) · klassning \(classified - read)")
    }

    static func stop(root: pid_t) -> Never {
        let overview = Classifier.overview(of: ProcessReader.snapshot())
        guard let task = overview.tasks.first(where: { $0.root.pid == root }) else {
            print("Ingen listad uppgift har rot-pid \(root).")
            exit(1)
        }
        print("Stänger [\(root)] \(task.title), \(task.members.count) processer")
        Task {
            let outcome = await Terminator.stop(task.members)
            print("signal: \(outcome.signalled), tvingade: \(outcome.forced), kvar: \(outcome.survivors)")
            exit(outcome.survivors == 0 ? 0 : 2)
        }
        dispatchMain()
    }

    static func render(to path: String) {
        _ = NSApplication.shared
        let model = PortvaktModel(overview: Classifier.overview(of: ProcessReader.snapshot()))
        let content = PanelView(model: model, scrolls: false)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else {
            print("Renderingen misslyckades.")
            exit(1)
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("Skrev \(path)")
        } catch {
            print("Kunde inte skriva \(path): \(error)")
            exit(1)
        }
    }
}
