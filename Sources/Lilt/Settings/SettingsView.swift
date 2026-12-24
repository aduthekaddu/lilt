import LiltCore
import SwiftUI

struct SettingsView: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    /// From `SettingsWidth.measured()`.
    let width: CGFloat
    /// Which tab is on screen, and how tall that tab's content is.
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    /// Reads the login item again. Does not register or unregister.
    let refreshLoginStatus: () -> Void
    /// Asks the window to match the tab on screen. `animate` is ignored while Reduce Motion is on.
    let refit: (String, Bool) -> Void

    /// A tab taller than its screen fills the window and scrolls.
    private var scrolls: Bool { selection.contentHeight > selection.screenLimit + 0.5 }

    private var signature: String {
        Self.layoutSignature(preferences: preferences, hud: hudReplacement, generation: selection.layoutGeneration)
    }

    /// What makes a tab taller or shorter: a revealed row, a note, an error, the HUD's state.
    static func layoutSignature(preferences: Preferences, hud: SystemHUDReplacement, generation: Int) -> String {
        [
            preferences.replaceSystemHUD ? "hud" : "",
            hud.status.rawValue,
            preferences.upcomingEvents ? "events" : "",
            preferences.calendarNote ?? "",
            preferences.shortcutUnavailable ? "shortcut" : "",
            "\(generation)",
        ].joined(separator: "\n")
    }

    var body: some View {
        SettingsTabs(preferences: preferences, hudReplacement: hudReplacement, selection: selection,
                     loginItems: loginItems, refreshLoginStatus: refreshLoginStatus, scrolls: scrolls)
            .frame(width: width, height: min(selection.contentHeight, selection.screenLimit), alignment: .top)
            // Pinned to the top while the window grows or shrinks around it.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear { refit(signature, false) }
            .onChange(of: selection.tab) { _, tab in
                if tab == .general { refreshLoginStatus() }
                refit(signature, true)
            }
            .onChange(of: signature) { _, new in refit(new, true) }
    }

    /// Used only when a tab has not been measured yet.
    static let initialHeight: CGFloat = 470
}

/// The seven tabs. `scrolls` fills the window so a tab taller than the screen can scroll;
/// otherwise each page is its natural height, which is what the window is measured from.
struct SettingsTabs: View {
    @Bindable var preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    @Bindable var selection: SettingsSelection
    let loginItems: LoginItemActions
    let refreshLoginStatus: () -> Void
    let scrolls: Bool

    var body: some View {
        TabView(selection: $selection.tab) {
            IslandSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .island, scrolls: scrolls))
            MotionSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .motion, scrolls: scrolls))
            AppearanceSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .appearance, scrolls: scrolls))
            MediaSettings(preferences: preferences)
                .modifier(SettingsPage(tab: .nowPlaying, scrolls: scrolls))
            ActivitySettings(preferences: preferences, hudReplacement: hudReplacement)
                .modifier(SettingsPage(tab: .activities, scrolls: scrolls))
            GeneralSettings(preferences: preferences, selection: selection, loginItems: loginItems,
                            refreshLoginStatus: refreshLoginStatus)
                .modifier(SettingsPage(tab: .general, scrolls: scrolls))
            AutomationSettings()
                .modifier(SettingsPage(tab: .automation, scrolls: scrolls))
        }
    }
}

/// The tab on screen, and the height of its content. The window controller and the view share one.
@MainActor @Observable
final class SettingsSelection {
    var tab = SettingsTab.island
    /// The tab's natural height, before the screen's limit.
    var contentHeight: CGFloat = SettingsView.initialHeight
    /// The most of that height the window's screen can show.
    var screenLimit: CGFloat = 10_000
    /// Bumped when a row appears or disappears inside a page the signature cannot see.
    var layoutGeneration = 0
    /// The "Open Lilt at login" failure. The window and the off-window measurement share it,
    /// so the window grows for that row.
    var loginError: String?
    /// The login item's last read. The approval line is part of it, so the window grows and
    /// shrinks with that row the same way it does for `loginError`.
    var loginStatus: LoginItemStatus = .notRegistered

    /// Stores a login-item read. A new error or approval line changes the window's height.
    func apply(_ toggle: LaunchAtLogin) {
        let errorChanged = loginError != toggle.error
        let approvalChanged = (loginStatus == .requiresApproval) != (toggle.status == .requiresApproval)
        loginStatus = toggle.status
        loginError = toggle.error
        if errorChanged || approvalChanged { layoutGeneration &+= 1 }
    }
}

/// One tab's page: at its natural height, or filling the window when the tab scrolls.
private struct SettingsPage: ViewModifier {
    let tab: SettingsTab
    let scrolls: Bool

    func body(content: Content) -> some View {
        Group {
            if scrolls {
                content.frame(maxHeight: .infinity, alignment: .top)
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .tabItem { tab.label }
        .tag(tab)
    }
}

/// The settings tabs, in order. Their titles also decide the window's width (`SettingsWidth`).
enum SettingsTab: CaseIterable {
    case island, motion, appearance, nowPlaying, activities, general, automation

    var title: String {
        switch self {
        case .island: "Island"
        case .motion: "Motion"
        case .appearance: "Appearance"
        case .nowPlaying: "Now Playing"
        case .activities: "Activities"
        case .general: "General"
        case .automation: "Automation"
        }
    }

    var symbol: String {
        switch self {
        case .island: "capsule.fill"
        case .motion: "wind"
        case .appearance: "paintpalette"
        case .nowPlaying: "music.note"
        case .activities: "square.stack.3d.up.fill"
        case .general: "gearshape"
        case .automation: "terminal"
        }
    }

    var label: Label<Text, Image> { Label(title, systemImage: symbol) }
}
