import AppKit
import LiltCore
import SwiftUI

struct AgentSettings: View {
    @Bindable var preferences: Preferences
    @LocalState private var installed: Set<AgentHookTarget> = []
    @LocalState private var statusMessage: String?

    private var cliPath: String {
        AgentHookInstaller.resolvedCLIPath(bundleURL: Bundle.main.bundleURL)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Watch AI coding agents", isOn: $preferences.agentHooksEnabled)
            } footer: {
                Text("Receives live tool calls, line diffs, and approval prompts from coding agents over a local Unix socket with zero idle CPU usage.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(AgentHookTarget.allCases) { target in
                    HStack(spacing: 10) {
                        Image(systemName: target.agentKind.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(LiltStyle.accent(target.agentKind.brandAccent))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(target.title)
                            Text("~/" + target.relativeConfigPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if installed.contains(target) {
                            Text("Installed")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.green)
                            Button("Remove") { remove(target) }
                                .controlSize(.small)
                        } else {
                            Button("Install") { install(target) }
                                .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("One-click hooks")
            } footer: {
                Text("Hooks invoke \(cliPath) directly and preserve all existing hooks in your config files. Press 1, 2, or 3 on a waiting approval to respond from the keyboard.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Other agents and scripts") {
                HStack {
                    Text("echo '{\"event\":\"PreToolUse\",\"tool_name\":\"Build\"}' | lilt hook --agent codex")
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer()
                    Button("Copy") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString("echo '{\"event\":\"PreToolUse\",\"tool_name\":\"Build\"}' | \(cliPath) hook --agent codex", forType: .string)
                        statusMessage = "Copied example command."
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { refreshStatus() }
    }

    private func refreshStatus() {
        installed = Set(AgentHookTarget.allCases.filter { AgentHookInstaller.isInstalled($0) })
    }

    private func install(_ target: AgentHookTarget) {
        do {
            try AgentHookInstaller.install(target, cliPath: cliPath)
            statusMessage = "Installed \(target.title) hooks."
            refreshStatus()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func remove(_ target: AgentHookTarget) {
        do {
            try AgentHookInstaller.uninstall(target)
            statusMessage = "Removed \(target.title) hooks."
            refreshStatus()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
