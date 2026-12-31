import AppKit
import LiltCore
import ServiceManagement
import SwiftUI

/// Reads and changes the login item. A debug launch that forces `requiresApproval` returns
/// that status and does not call the service.
@MainActor
struct LoginItemActions {
    var status: () -> LoginItemStatus
    var register: () throws -> Void
    var unregister: () throws -> Void
    var openApprovalSettings: () -> Void

    static func live(debugInterface: Bool) -> LoginItemActions {
        let arguments = CommandLine.arguments
        return LoginItemActions(
            status: {
                DebugLoginStatus.resolved(debugInterface: debugInterface, arguments: arguments) {
                    Self.mapped(SMAppService.mainApp.status)
                }
            },
            register: {
                try DebugLoginStatus.callService({ try SMAppService.mainApp.register() },
                                                 debugInterface: debugInterface, arguments: arguments)
            },
            unregister: {
                try DebugLoginStatus.callService({ try SMAppService.mainApp.unregister() },
                                                  debugInterface: debugInterface, arguments: arguments)
            },
            openApprovalSettings: { SMAppService.openSystemSettingsLoginItems() }
        )
    }

    private static func mapped(_ status: SMAppService.Status) -> LoginItemStatus {
        if status == .requiresApproval { return .requiresApproval }
        if status == .enabled { return .enabled }
        if status == .notFound { return .notFound }
        return .notRegistered
    }
}

struct GeneralSettings: View {
    @Bindable var preferences: Preferences
    let hotKey: GlobalHotKey
    let state: SettingsState
    let loginItems: LoginItemActions

    var body: some View {
        Form {
            Section {
                // The binding setter is the user's move, and the only call that registers or
                // unregisters. It then stores the status read after that call. That write does
                // not enter this setter, so a failure's message stays up.
                Toggle("Open Lilt at login", isOn: Binding(get: { state.login.status.isOn }, set: userSetLaunchAtLogin))
                if let approval = state.login.status.approvalMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(approval)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open Login Items") { loginItems.openApprovalSettings() }
                            .controlSize(.small)
                    }
                }
                if let loginError = state.login.error {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Show the menu bar icon", isOn: $preferences.showMenuBarIcon)
            } footer: {
                Text("Without the icon, right-click the island to open Settings.").foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Open and close the island") {
                    ShortcutRecorder(shortcut: $preferences.shortcut, hotKey: hotKey)
                }
                if case .failed(let problem) = hotKey.status {
                    Label(problem == .refused ? "Not available" : preferences.shortcut == preferences.lineShortcut
                          ? "Opens the quick line already" : "Used by another app", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Keyboard shortcut")
            } footer: {
                Text(shortcutNote).foregroundStyle(.secondary)
            }
            Section {
                LiveFootprintRows(isOnScreen: state.isOnScreen)
            } header: {
                Text("Live footprint")
            } footer: {
                Text("Measured directly from the macOS kernel only while this window is visible. At rest, Lilt schedules zero polling timers.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent("Version", value: AppVersion.display(short: Self.info("CFBundleShortVersionString"),
                                                                    build: Self.info("CFBundleVersion")))
                LabeledContent("License", value: AppVersion.license)
                HStack(spacing: 16) {
                    // They open in the browser; Lilt itself never goes online.
                    Link("Help", destination: AppVersion.helpURL)
                    Link("Report a Bug", destination: AppVersion.reportBugURL)
                    Link("What's New", destination: AppVersion.whatsNewURL)
                    Spacer()
                    Button("Quit Lilt") { NSApp.terminate(nil) }
                }
            } header: {
                Text("About")
            } footer: {
                Text("A little motion. A lot of magic.").foregroundStyle(.secondary)
            }
        }
        .onAppear { state.login.refresh(status: loginItems.status) }
    }

    private var shortcutNote: String {
        switch hotKey.status {
        case .off, .active:
            "Works in every app. It does nothing after you choose Hide Island, or in a fullscreen app if you hide activities there."
        case .recording(needsModifier: false):
            "Press a key together with Control, Option or Command. Press Escape to cancel."
        case .recording(needsModifier: true):
            "Hold Control, Option or Command while you press the key."
        case .failed(.usedByAnotherApp):
            preferences.shortcut == preferences.lineShortcut ? "Choose a different shortcut, or change the one in Settings > Quick Line."
                : "Choose a different shortcut, or free this one in the other app and record it again."
        case .failed(.refused):
            "macOS did not accept this shortcut. Record it again, or choose a different one."
        }
    }

    /// Registers or unregisters for one user move of the switch, then stores the status read
    /// after that call.
    private func userSetLaunchAtLogin(_ wantsEnabled: Bool) {
        state.login.userSet(wantsEnabled, register: loginItems.register, unregister: loginItems.unregister,
                            status: loginItems.status)
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}

/// The shortcut on a button. Pressing the button records the next keys as the new shortcut.
struct ShortcutRecorder: View {
    @Binding var shortcut: IslandShortcut?
    let hotKey: GlobalHotKey
    var purpose = "open and close the island"

    var body: some View {
        HStack(spacing: 8) {
            Button(hotKey.isRecording ? "Press the keys…" : shortcut?.title ?? "Record Shortcut") {
                if hotKey.isRecording {
                    hotKey.stopRecording()
                } else {
                    hotKey.record { shortcut = $0 }
                }
            }
            .accessibilityLabel(Text("Shortcut to \(purpose)"))
            .accessibilityValue(Text(hotKey.isRecording ? "Recording, press the keys" : shortcut?.spokenTitle ?? "None"))
            .accessibilityHint(Text("Records a new shortcut"))
            if shortcut != nil, !hotKey.isRecording {
                Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Clear")
                    .accessibilityLabel(Text("Clear the shortcut"))
            }
        }
        .onDisappear { hotKey.stopRecording() }
    }
}

/// Samples Lilt's own memory, CPU, and wakeup footprint only while the Settings window is visible.
private struct LiveFootprintRows: View {
    let isOnScreen: Bool
    @LocalState private var previous: ProcessHealthSnapshot?
    @LocalState private var rates: ProcessHealthRates?

    var body: some View {
        Group {
            LabeledContent("Memory", value: rates.map { String(format: "%.1f MB", $0.memoryMB) } ?? "--")
                .monospacedDigit()
            LabeledContent("CPU", value: rates.map { String(format: "%.2f%%", $0.cpuPercent) } ?? "--")
                .monospacedDigit()
            LabeledContent("Idle wakeups", value: rates.map { String(format: "%.1f / s", $0.wakeupsPerSecond) } ?? "--")
                .monospacedDigit()
        }
        .task(id: isOnScreen) {
            guard isOnScreen else {
                previous = nil
                return
            }
            if let first = ProcessHealthSnapshot.capture() {
                previous = first
                rates = ProcessHealthRates.compute(from: nil, to: first)
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let current = ProcessHealthSnapshot.capture() else { continue }
                rates = ProcessHealthRates.compute(from: previous, to: current)
                previous = current
            }
        }
    }
}
