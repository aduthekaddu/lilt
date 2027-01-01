import LiltCore
import SwiftUI

/// What the card shows instead of the work, once the user asks for it below.
enum AgentListing: Equatable {
    case tasks(AgentTasks)
    case files([AgentChangedFile], folder: String?, place: AgentPlace?)

    /// A list that grows stays where it is.
    var list: AgentDesk.List { switch self { case .tasks: .tasks; case .files: .files } }
}

struct AgentListingView: View {
    let listing: AgentListing
    let scale: (Double) -> Double

    static let row = 19.0

    var body: some View {
        let margin = scale(AgentPeek.cardPadding - 2)
        ScrollViewReader { rows in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch listing {
                    case .tasks(let tasks):
                        ForEach(Array(tasks.items.enumerated()), id: \.offset) { AgentTaskRow(task: $1, scale: scale).id($0) }
                    case .files(let files, let folder, let place):
                        ForEach(Array(files.enumerated()), id: \.offset) { AgentFileRow(file: $1, folder: folder, place: place, scale: scale).id($0) }
                    }
                }
                .padding(.vertical, margin)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Rows go softly at both ends. The first and the last one stand clear of it.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: margin)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: margin)
                }
            }
            .onAppear { rows.scrollTo(start, anchor: .center) }
            .onChange(of: start) { rows.scrollTo(start, anchor: .center) }
        }
    }

    /// What it does now, and the file that came last.
    private var start: Int {
        switch listing {
        case .tasks(let tasks): tasks.items.firstIndex { $0.state == .current } ?? tasks.items.firstIndex { $0.state == .open } ?? max(0, tasks.items.count - 1)
        case .files(let files, _, _): max(0, files.count - 1)
        }
    }
}

private struct AgentTaskRow: View {
    let task: AgentTasks.Item
    let scale: (Double) -> Double

    var body: some View {
        HStack(spacing: scale(8)) {
            Image(systemName: symbol).font(.system(size: scale(11), weight: .semibold)).foregroundStyle(color).frame(width: scale(14))
            Text(task.title).font(.system(size: scale(12), weight: task.state == .current ? .semibold : .medium))
                .foregroundStyle(task.state == .current ? LiltStyle.primary : task.state == .done ? LiltStyle.tertiary : LiltStyle.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, scale(AgentPeek.cardPadding + 1))
        .frame(height: scale(AgentListingView.row))
        .help(task.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(task.title))
        .accessibilityValue(Text(task.state == .current ? "In progress" : task.state == .done ? "Done" : "Not started"))
    }

    private var symbol: String { switch task.state { case .open: "circle"; case .current: "circle.inset.filled"; case .done: "checkmark.circle.fill" } }
    private var color: Color { switch task.state { case .open: LiltStyle.tertiary; case .current: AgentWork.run.color; case .done: AgentWork.edit.color.opacity(0.7) } }
}

/// A changed file. A press opens it in the editor.
private struct AgentFileRow: View {
    let file: AgentChangedFile
    let folder: String?
    let place: AgentPlace?
    let scale: (Double) -> Double
    @Environment(\.islandActions) private var actions
    @LocalState private var isHovered = false

    var body: some View {
        let around = file.place(in: folder)
        Button { open() } label: {
            HStack(spacing: scale(7)) {
                Text(file.name).font(.system(size: scale(12), weight: .semibold)).strikethrough(file.isDeleted)
                    .foregroundStyle(file.isDeleted ? LiltStyle.secondary : LiltStyle.primary).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Text(around).font(.system(size: scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                if isHovered, !file.isDeleted { Image(systemName: "arrow.up.forward").font(.system(size: scale(9), weight: .bold)).foregroundStyle(LiltStyle.secondary) }
                if file.isDeleted { Text("Deleted").font(.system(size: scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary) }
                AgentDiffCount(added: file.added, removed: file.removed, size: scale(11))
            }
            .padding(.horizontal, scale(AgentPeek.cardPadding + 1))
            .frame(height: scale(AgentListingView.row))
            .background { if isHovered, !file.isDeleted { Rectangle().fill(Color.white.opacity(0.08)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(file.isDeleted ? "\(file.name) is deleted" : "Open \(file.name)")
        .contextMenu {
            if !file.isDeleted { Button("Open \(file.name)", systemImage: "arrow.up.forward") { open() } }
            if let location, !file.isDeleted { Button("Show in Finder", systemImage: "folder") { actions?.showFile(location) } }
            Button("Copy Path", systemImage: "doc.on.doc") { actions?.copyText(location ?? file.path) }
        }
        .accessibilityLabel(Text("\(file.name), \(file.isDeleted ? "deleted, " : "")\(file.added) lines added, \(file.removed) removed"))
        .accessibilityHint(Text(file.isDeleted ? "" : "Opens it in your editor"))
    }

    private var location: String? { AgentChangedFile.location(of: file.path, in: folder) }
    private func open() { if let location, !file.isDeleted { actions?.openFile(location, nil, place) } }
}

/// The small buttons at the corner of the card: what can be done with what it shows. They come with the pointer.
struct AgentCardTools: View {
    enum Tool: Equatable {
        case copy(String, name: String)
        case open(String, line: Int?, AgentPlace?)

        var title: String {
            switch self {
            case .copy(_, let name): "Copy \(name)"
            case .open(let path, _, _): "Open \((path as NSString).lastPathComponent)"
            }
        }

        var symbol: String { switch self { case .copy: "doc.on.doc"; case .open: "arrow.up.forward.square" } }
    }

    let tools: [Tool]
    let shows: Bool
    let scale: (Double) -> Double
    @Environment(\.islandActions) private var actions
    @LocalState private var didCopy: Tool?

    var body: some View {
        HStack(spacing: scale(4)) {
            ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                Button { use(tool) } label: {
                    Image(systemName: didCopy == tool ? "checkmark" : tool.symbol).font(.system(size: scale(10.5), weight: .semibold))
                        .foregroundStyle(didCopy == tool ? LiltStyle.charging : LiltStyle.primary)
                        .contentTransition(.identity)
                        .frame(width: scale(23), height: scale(21))
                        // Opaque, so no letter shows through it.
                        .background(RoundedRectangle(cornerRadius: scale(6), style: .continuous).fill(Color(white: 0.2)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tool.title)
                .accessibilityLabel(Text(tool.title))
            }
        }
        .padding(scale(5))
        .opacity(shows ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: shows)
    }

    private func use(_ tool: Tool) {
        switch tool {
        case .open(let path, let line, let place): actions?.openFile(path, line, place)
        case .copy(let text, _):
            actions?.copyText(text)
            didCopy = tool
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                if didCopy == tool { didCopy = nil }
            }
        }
    }
}

extension View {
    /// The same as the buttons at the corner, in a menu. A request keeps its card free of anything on top of it.
    func agentToolMenu(_ tools: [AgentCardTools.Tool], _ actions: IslandActions?) -> some View {
        contextMenu {
            ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                Button(tool.title, systemImage: tool.symbol) {
                    switch tool {
                    case .open(let path, let line, let place): actions?.openFile(path, line, place)
                    case .copy(let text, _): actions?.copyText(text)
                    }
                }
            }
        }
    }
}
