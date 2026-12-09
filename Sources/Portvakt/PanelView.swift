import Combine
import SwiftUI

struct PanelView: View {
    let model: PortvaktModel
    var scrolls = true
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(model: model)
            Divider()
            if model.overview.groups.isEmpty {
                Text("Inga dev-servrar igång.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else if scrolls {
                ScrollView {
                    groupList.onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        listHeight = height
                    }
                }
                .frame(height: min(max(listHeight, 40), 560))
            } else {
                groupList
            }
            Divider()
            Footer(model: model)
        }
        .frame(width: 480)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await model.refresh() }
        }
    }

    private var groupList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.overview.groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider().padding(.horizontal, 14) }
                GroupSection(group: group, model: model, now: model.overview.takenAt)
            }
        }
    }
}

private struct Header: View {
    let model: PortvaktModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Portvakt").font(.headline)
            Text(verbatim: summary).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Uppdatera")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var summary: String {
        let tasks = model.overview.tasks
        guard !tasks.isEmpty else { return "" }
        let fromClaude = tasks.count(where: \.isFromClaude)
        return fromClaude > 0 ? "\(tasks.count) igång, \(fromClaude) från Claude" : "\(tasks.count) igång"
    }
}

private struct GroupSection: View {
    let group: ProjectGroup
    let model: PortvaktModel
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: group.name).font(.headline).lineLimit(1)
                Text(verbatim: Format.abbreviate((group.path as NSString).deletingLastPathComponent))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(group.path)
                Spacer(minLength: 8)
                if group.tasks.count > 1 {
                    Button("Stäng alla") { model.stop(group) }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Stäng alla \(group.tasks.count) i \(group.name) på en gång")
                }
            }
            ForEach(group.tasks) { task in
                TaskRow(task: task, groupPath: group.path, model: model, now: now)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct TaskRow: View {
    let task: DevTask
    let groupPath: String
    let model: PortvaktModel
    let now: Date

    private var age: TimeInterval { now.timeIntervalSince(task.start) }
    private var isOld: Bool { age >= 86_400 }
    private var isStopping: Bool { model.stopping.contains(task.id) }

    /// The task's folder inside the project, such as `src/api`, when it isn't the project root.
    private var subfolder: String? {
        guard task.directory.hasPrefix(groupPath + "/") else { return nil }
        return String(task.directory.dropFirst(groupPath.count + 1))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            OriginIcon(origin: task.origin)
                .help(Format.originDetail(task.origin, now: now))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: task.title)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(task.command)
                HStack(spacing: 6) {
                    ports
                    if let subfolder {
                        Text(verbatim: "·").foregroundStyle(.tertiary)
                        Text(verbatim: subfolder)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Text(verbatim: "·").foregroundStyle(.tertiary)
                    Text(verbatim: Format.origin(task.origin, groupPath: groupPath))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(Format.originDetail(task.origin, now: now))
                }
                .font(.caption)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: Format.age(age))
                    .foregroundStyle(isOld ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fontWeight(isOld ? .semibold : .regular)
                Text(verbatim: Format.memory(task.residentBytes))
                    .foregroundStyle(.tertiary)
            }
            .font(.caption.monospacedDigit())
            HStack(spacing: 4) {
                Button {
                    model.reveal(task.directory)
                } label: {
                    Image(systemName: "folder")
                }
                .help("Öppna \(Format.abbreviate(task.directory)) i Finder")
                Button {
                    model.stop(task)
                } label: {
                    Image(systemName: isStopping ? "hourglass" : "stop.circle")
                }
                .help(stopHelp)
                .disabled(isStopping)
            }
            .buttonStyle(.borderless)
            .imageScale(.large)
        }
        .opacity(isStopping ? 0.5 : 1)
    }

    @ViewBuilder private var ports: some View {
        if task.ports.isEmpty {
            Text("ingen port")
                .foregroundStyle(.secondary)
                .help("Lyssnar inte på någon port. Ett skript som bevakar något, eller en server som har hängt sig.")
        } else {
            ForEach(task.ports.prefix(3), id: \.self) { port in
                Button {
                    model.open(port: port)
                } label: {
                    Text(verbatim: ":\(port)")
                }
                .buttonStyle(.link)
                .help("Öppna http://localhost:\(String(port))")
            }
            if task.ports.count > 3 {
                Text(verbatim: "+\(task.ports.count - 3)")
                    .foregroundStyle(.secondary)
                    .help(task.ports.dropFirst(3).map(String.init).joined(separator: ", "))
            }
        }
    }

    private var stopHelp: String {
        let count = task.members.count
        let action = count == 1 ? "Stäng processen" : "Stäng alla \(count) processer"
        if case .claude = task.origin {
            return action + ". Claude-sessionen märker det och svarar kort."
        }
        return action
    }
}

private struct OriginIcon: View {
    let origin: Origin

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .frame(width: 18)
    }

    private var symbol: String {
        switch origin {
        case .claude, .claudeClosed: "sparkle"
        case .orphan: "exclamationmark.triangle"
        case .terminal: "terminal"
        }
    }

    private var color: Color {
        switch origin {
        case .claude: .orange
        case .claudeClosed, .orphan: .red
        case .terminal: .secondary
        }
    }
}

private struct Footer: View {
    let model: PortvaktModel
    @State private var showsSessions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let oldest = model.overview.sessions.first {
                Button {
                    showsSessions.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showsSessions ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                            .frame(width: 10)
                        Text(verbatim: "\(model.overview.sessions.count) Claude-sessioner öppna, den äldsta i \(Format.age(model.overview.takenAt.timeIntervalSince(oldest.start)))")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                if showsSessions { sessionList }
            }
            if let notice = model.notice {
                Text(verbatim: notice).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Toggle("Starta vid inloggning", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                Spacer()
                Button("Avsluta Portvakt") { NSApplication.shared.terminate(nil) }
            }
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.overview.sessions) { session in
                HStack(spacing: 8) {
                    Text(verbatim: Format.abbreviate(session.directory))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 8)
                    Text(verbatim: Format.age(model.overview.takenAt.timeIntervalSince(session.start)))
                        .monospacedDigit()
                    Text(verbatim: Format.memory(session.residentBytes))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                }
            }
            Text("Stäng gamla sessioner där de körs, till exempel i herdr. Samtalen går att öppna igen med claude --resume.")
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(.leading, 15)
    }
}

struct MenuBarLabel: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(Image(systemName: "server.rack")) \(String(count))")
        } else {
            Image(systemName: "server.rack")
        }
    }
}
