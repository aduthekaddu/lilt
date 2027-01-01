import LiltCore
import SwiftUI

/// The pages in a sidebar, and the chosen page's form beside it.
struct SettingsView: View {
    let preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    let mediaBridge: MediaBridgeStatus
    let hotKey: GlobalHotKey
    @Bindable var state: SettingsState
    let loginItems: LoginItemActions

    private static let sidebarWidth: CGFloat = 200
    static let width: CGFloat = sidebarWidth + 540

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, id: \.self, selection: $state.page) { page in
                Label { Text(page.title) } icon: { SettingsIcon(symbol: page.symbol, color: page.color) }
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: Self.sidebarWidth, ideal: Self.sidebarWidth, max: Self.sidebarWidth)
        } detail: {
            page
                .formStyle(.grouped)
                .navigationTitle(state.page.title)
        }
    }

    @ViewBuilder private var page: some View {
        switch state.page {
        case .island: IslandSettings(preferences: preferences)
        case .toolbox: ToolboxSettings(preferences: preferences, isOnScreen: state.isOnScreen)
        case .motion: MotionSettings(preferences: preferences, isOnScreen: state.isOnScreen)
        case .appearance: AppearanceSettings(preferences: preferences)
        case .companion: CompanionSettings(preferences: preferences, isOnScreen: state.isOnScreen)
        case .agents: AgentSettings(preferences: preferences)
        case .nowPlaying: MediaSettings(preferences: preferences, bridge: mediaBridge)
        case .activities: ActivitySettings(preferences: preferences, hudReplacement: hudReplacement)
        case .general: GeneralSettings(preferences: preferences, hotKey: hotKey, state: state, loginItems: loginItems)
        case .automation: AutomationSettings()
        }
    }
}

/// What the settings window shows besides the preferences. It outlives the window, so Settings
/// opens again on the page it was closed on.
@MainActor @Observable
final class SettingsState {
    var page = SettingsPage.island
    /// Some part of the window can be seen: false while it is closed, minimised or covered.
    var isOnScreen = false
    /// The "Open Lilt at login" switch: the login item's last read, and why its last change failed.
    var login = LaunchAtLogin(status: .notRegistered)
}

/// The settings pages, in the sidebar's order.
enum SettingsPage: CaseIterable {
    case island, toolbox, motion, appearance, companion, agents, nowPlaying, activities, general, automation

    var title: String {
        switch self {
        case .island: "Island"
        case .toolbox: "Toolbox"
        case .motion: "Motion"
        case .appearance: "Appearance"
        case .companion: "Companion"
        case .agents: "AI Agents"
        case .nowPlaying: "Now Playing"
        case .activities: "Activities"
        case .general: "General"
        case .automation: "Automation"
        }
    }

    var symbol: String {
        switch self {
        case .island: "capsule.fill"
        case .toolbox: "square.grid.2x2.fill"
        case .motion: "wind"
        case .appearance: "paintpalette.fill"
        case .companion: "face.smiling.inverse"
        case .agents: "sparkles"
        case .nowPlaying: "music.note"
        case .activities: "square.stack.3d.up.fill"
        case .general: "gearshape.fill"
        case .automation: "terminal"
        }
    }

    var color: Color {
        switch self {
        case .island: .indigo
        case .toolbox: .mint
        case .motion: .teal
        case .appearance: .blue
        case .companion: .purple
        case .agents: .orange
        case .nowPlaying: .pink
        case .activities: .yellow
        case .general: .gray
        case .automation: .green
        }
    }
}

/// A symbol in a small coloured square, as in System Settings.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.65, height: size * 0.65)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .accessibilityHidden(true)
    }
}
