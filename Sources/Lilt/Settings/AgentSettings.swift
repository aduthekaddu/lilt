import AppKit
import LiltCore
import SwiftUI

/// Connects coding agents to the island.
struct AgentSettings: View {
    @Bindable var preferences: Preferences
    @LocalState var connections = AgentConnections()
    @LocalState private var didCopy = false

    var body: some View {
        let present = connections.present
        Form {
            Section {
                Toggle("Show coding agents", isOn: $preferences.agentHooksEnabled)
            } footer: {
                note("Each session gets its own Pip. You see what it changes and runs as it happens, and you answer its questions from the island.")
            }

            Section {
                ForEach(present) { row($0) }
                if present.isEmpty { Text("Lilt found no coding agent on this Mac.").foregroundStyle(.secondary) }
                notice
            } header: {
                Text("Agents on this Mac")
            } footer: {
                note("Connecting adds Lilt to the agent's own settings and leaves every other line as it is. You see the change first, and Lilt keeps a copy of the file. A session that is already open connects when you start it again.")
            }
            .disabled(!preferences.agentHooksEnabled)

            if connections.status[.claude] == .current {
                Section {
                    Toggle("Show Claude's plan limits and memory", isOn: Binding { connections.readsLimits } set: { connections.setReadsLimits($0) })
                } footer: {
                    note("Claude Code tells these only to its status line, so this puts Lilt in front of it. A status line you already have looks the same as before. Codex shows them without this.")
                }
            }

            Section {
                LabeledContent {
                    Button(didCopy ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        didCopy = NSPasteboard.general.setString(example, forType: .string)
                    }
                } label: {
                    Text(example).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                }
            } header: {
                Text("Your own scripts")
            } footer: {
                note("Any program can show its work the same way.")
            }
        }
        .onAppear { connections.refresh() }
        .sheet(item: $connections.review) { review in
            AgentChangeSheet(review: review, confirm: connections.confirm) { connections.review = nil }
        }
    }

    /// What came of the last change, with the one press that takes it back.
    @ViewBuilder private var notice: some View {
        switch connections.notice {
        case .done(let text, let undo):
            HStack {
                Label { Text(text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                if let undo { Button("Undo") { connections.undo(undo.target) }.help("Puts \(undo.target.title)'s settings back as they were") }
            }
            .font(.callout)
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }

    private var example: String { #"echo '{"event": "pretooluse", "tool_name": "Bash", "tool_input": {"command": "make"}}' | \#(connections.cliPath) hook --agent "My script""# }

    private func row(_ target: AgentHookTarget) -> some View {
        let state = connections.status[target] ?? .absent
        return HStack(spacing: 12) {
            PipView(mood: state == .current ? .calm : .sleepy, tint: target.agent.tint, size: 26)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black))
                .saturation(state == .current ? 1 : 0.3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(target.title)
                Text(detail(target, state)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if let copies = connections.copies[target], !copies.isEmpty { copiesMenu(target, copies) }
            switch state {
            case .absent: Button("Connect…") { connections.connect(target) }
            case .outdated: Button("Update…") { connections.connect(target) }
            case .current: Button("Disconnect…") { connections.disconnect(target) }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func detail(_ target: AgentHookTarget, _ state: AgentHookInstaller.Status) -> String {
        switch state {
        case .outdated: "Connected by another version of Lilt"
        case .current where target == .codex: "Codex asks once whether to trust Lilt"
        case .current where target == .opencode: "If OpenCode is open now, run “opencode reload” once"
        case .current, .absent: target.canAnswer ? "Shows its work, and takes your answers" : "Shows its work"
        }
    }

    private func note(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private func copiesMenu(_ target: AgentHookTarget, _ copies: [AgentSettingsCopy]) -> some View {
        Menu {
            Section("Put the settings back as they were") {
                ForEach(copies) { copy in Button(name(copy)) { connections.putBack(copy, of: target) } }
            }
            Divider()
            Button("Show the Copies in Finder") { NSWorkspace.shared.activateFileViewerSelecting(copies.prefix(1).map(\.folder)) }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Copies of \(target.title)'s settings from before Lilt changed them")
        .accessibilityLabel(Text("Copies of \(target.title)'s settings"))
    }

    private func name(_ copy: AgentSettingsCopy) -> String {
        let date = copy.savedAt.formatted(date: .abbreviated, time: .shortened)
        return switch copy.reason {
        case .connect: "\(date), before Lilt was connected"
        case .disconnect: "\(date), before Lilt was disconnected"
        case .limits: "\(date), before the status line changed"
        case .restore: "\(date), before a copy was put back"
        }
    }
}
