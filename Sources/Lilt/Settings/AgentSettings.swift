import AppKit
import LiltCore
import SwiftUI

/// Connects coding agents to the island.
struct AgentSettings: View {
    @Bindable var preferences: Preferences
    @LocalState private var status: [AgentHookTarget: AgentHookInstaller.Status] = [:]
    @LocalState private var readsLimits = false
    @LocalState private var problem: String?
    @LocalState private var didCopy = false

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var cliPath: String { AgentHookInstaller.cliPath(bundle: Bundle.main.bundleURL) }

    var body: some View {
        let present = AgentHookTarget.allCases.filter { $0.isPresent(home: home) || status[$0] == .current || status[$0] == .outdated }
        Form {
            Section {
                Toggle("Show coding agents", isOn: $preferences.agentHooksEnabled)
            } footer: {
                note("Each session gets its own Pip. You see what it changes and runs as it happens, and you answer its questions from the island.")
            }

            Section {
                ForEach(present) { row($0) }
                if present.isEmpty { Text("Lilt found no coding agent on this Mac.").foregroundStyle(.secondary) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
            } header: {
                Text("Agents on this Mac")
            } footer: {
                note("Connecting adds Lilt to the agent's own settings and changes nothing else in them. A session that is already open connects when you start it again.")
            }
            .disabled(!preferences.agentHooksEnabled)

            if status[.claude] == .current {
                Section {
                    Toggle("Show Claude's plan limits and memory", isOn: Binding { readsLimits } set: { reads in
                        attempt { try AgentHookInstaller.setReadsLimits(reads, cliPath: cliPath) }
                    })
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
        .onAppear(perform: refresh)
    }

    private var example: String { #"echo '{"event": "pretooluse", "tool_name": "Bash", "tool_input": {"command": "make"}}' | \#(cliPath) hook --agent "My script""# }

    private func row(_ target: AgentHookTarget) -> some View {
        let state = status[target] ?? .absent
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
            switch state {
            case .absent: Button("Connect") { connect(target) }
            case .outdated: Button("Update") { connect(target) }
            case .current: Button("Disconnect") { attempt { try AgentHookInstaller.uninstall(target) } }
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

    private func connect(_ target: AgentHookTarget) { attempt { try AgentHookInstaller.install(target, cliPath: cliPath) } }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        refresh()
    }

    private func refresh() {
        let path = cliPath
        status = Dictionary(uniqueKeysWithValues: AgentHookTarget.allCases.map { ($0, AgentHookInstaller.status($0, cliPath: path)) })
        readsLimits = AgentHookInstaller.readsLimits()
    }
}
