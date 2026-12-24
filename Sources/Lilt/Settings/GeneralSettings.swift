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
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    let refreshLoginStatus: () -> Void

    var body: some View {
        Form {
            Section {
                // The binding setter is the user's move, and the only call that registers or
                // unregisters. It then stores the status read after that call. That write does
                // not enter this setter, so a failure's message stays up.
                Toggle("Open Lilt at login", isOn: Binding(get: { selection.loginStatus.isOn }, set: userSetLaunchAtLogin))
                if let approval = selection.loginStatus.approvalMessage {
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
                if let loginError = selection.loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Show the menu bar icon", isOn: $preferences.showMenuBarIcon)
            } footer: {
                Text("Without the menu bar icon, right-click the island for settings.").foregroundStyle(.secondary)
            }
            Section {
                Picker("Open and close the island", selection: $preferences.shortcutName) {
                    ForEach(IslandShortcut.allCases, id: \.self) { shortcut in Text(shortcut.title).tag(shortcut.rawValue) }
                }
            } header: {
                Text("Keyboard shortcut")
            } footer: {
                Text(preferences.shortcutUnavailable
                     ? "Another app already uses this shortcut. Choose a different one."
                     : "Works from any app, with no permission needed. It does nothing while the island is hidden.")
                    .foregroundStyle(.secondary)
            }
            Section("About") {
                LabeledContent("Version", value: AppVersion.display(short: Self.info("CFBundleShortVersionString"),
                                                                    build: Self.info("CFBundleVersion")))
                LabeledContent("License", value: AppVersion.license)
                LabeledContent("Project") {
                    // Opens in the browser; Lilt itself never goes online.
                    Link(AppVersion.projectURL.host().map { $0 + AppVersion.projectURL.path() } ?? AppVersion.projectURL.absoluteString,
                         destination: AppVersion.projectURL)
                }
                Text("A little motion. A lot of magic.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshLoginStatus() }
    }

    /// Registers or unregisters for one user move of the switch, then stores the status read
    /// after that call.
    private func userSetLaunchAtLogin(_ wantsEnabled: Bool) {
        var toggle = LaunchAtLogin(status: selection.loginStatus, error: selection.loginError)
        toggle.userSet(wantsEnabled, register: loginItems.register, unregister: loginItems.unregister,
                       status: loginItems.status)
        selection.apply(toggle)
    }

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
