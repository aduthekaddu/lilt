import LiltCore
import LiltletKit
import SwiftUI

/// The pages in a sidebar, and the chosen page's form beside it. While something is typed into the search, the sidebar
/// has what it finds in place of the pages.
struct SettingsView: View {
    let preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    let mediaBridge: MediaBridgeStatus
    let hotKeys: HotKeys
    var quickLine: QuickLineSource?
    var liltlets: LiltletSource?
    @Bindable var state: SettingsState
    let loginItems: LoginItemActions

    private static let sidebarWidth: CGFloat = 200
    static let width: CGFloat = sidebarWidth + 540

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(state: state)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: Self.sidebarWidth, ideal: Self.sidebarWidth, max: Self.sidebarWidth)
        } detail: {
            ScrollViewReader { scroll in
                SettingsPageContent(preferences: preferences, hudReplacement: hudReplacement, mediaBridge: mediaBridge, hotKeys: hotKeys,
                                    quickLine: quickLine, liltlets: liltlets, state: state, loginItems: loginItems)
                    .environment(\.foundItem, state.lit)
                    .task(id: state.lit) { await lead(to: state.lit, in: scroll) }
            }
            .navigationTitle(state.page.title)
        }
    }

    /// Scrolls to what was found, once its page is there, and lets it shine for a moment.
    private func lead(to found: String?, in scroll: ScrollViewProxy) async {
        guard let found else { return }
        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
        withAnimation(preferences.motion.reduceMotion ? nil : .easeInOut(duration: 0.25)) { scroll.scrollTo(found, anchor: .center) }
        do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
        state.lit = nil
    }
}

/// The chosen page.
struct SettingsPageContent: View {
    let preferences: Preferences
    let hudReplacement: SystemHUDReplacement
    let mediaBridge: MediaBridgeStatus
    let hotKeys: HotKeys
    var quickLine: QuickLineSource?
    var liltlets: LiltletSource?
    let state: SettingsState
    let loginItems: LoginItemActions

    var body: some View {
        page.formStyle(.grouped)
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
        case .quickLine: if let quickLine { QuickLineSettings(preferences: preferences, hotKeys: hotKeys, source: quickLine) }
        case .liltlets: if let liltlets { LiltletSettings(preferences: preferences, source: liltlets) }
        case .shortcuts: ShortcutSettings(preferences: preferences, hotKeys: hotKeys)
        case .general: GeneralSettings(preferences: preferences, state: state, loginItems: loginItems)
        case .backup: BackupSettings(preferences: preferences, state: state)
        case .automation: AutomationSettings()
        }
    }
}

/// What the settings window shows besides the preferences. It outlives the window, so Settings
/// opens again on the page it was closed on.
@MainActor @Observable
final class SettingsState {
    var page: SettingsPage {
        get { visits[place] }
        set {
            guard newValue != page else { return }
            // As in a browser: going somewhere else forgets the pages ahead.
            visits.removeSubrange((place + 1)...)
            visits.append(newValue)
            if visits.count > Self.mostVisits { visits.removeFirst() }
            place = visits.count - 1
            (found, lit) = (nil, nil)
        }
    }
    private var visits = [SettingsPage.island]
    private var place = 0
    private static let mostVisits = 50
    /// The settings file that is read or written. It goes on while another page is open.
    let files = BackupSettings.Files()
    /// What is typed into the search.
    var query = ""
    /// The control the user was led to on this page, by its id. The search keeps it chosen.
    private(set) var found: String?
    /// The same for as long as it shines.
    var lit: String?
    /// Some part of the window can be seen: false while it is closed, minimised or covered.
    var isOnScreen = false
    /// The "Open Lilt at login" switch: the login item's last read, and why its last change failed.
    var login = LaunchAtLogin(status: .notRegistered)

    var canGoBack: Bool { place > 0 }
    var canGoForward: Bool { place < visits.count - 1 }
    func goBack() { if canGoBack { go(to: place - 1) } }
    func goForward() { if canGoForward { go(to: place + 1) } }

    private func go(to place: Int) {
        self.place = place
        (found, lit) = (nil, nil)
    }

    /// Goes to a control and lights it up.
    func show(_ item: String) {
        guard let page = SettingsItem.withID(item)?.page else { return }
        self.page = page
        found = item
        lit = item
    }

    /// Return in the search: goes to the chosen result, or to the first.
    func showResult() {
        let results = SettingsItem.found(for: query)
        if let result = results.first(where: { $0.id == found }) ?? results.first { show(result.id) }
    }
}

/// The pages, or what the search found.
private struct SettingsSidebar: View {
    @Bindable var state: SettingsState

    private enum Entry: Hashable { case page(SettingsPage), item(String) }

    var body: some View {
        let found = SettingsItem.found(for: state.query)
        List(selection: Binding<Entry?> { state.query.isEmpty ? .page(state.page) : state.found.map(Entry.item) } set: { entry in
            switch entry {
            case .page(let page): state.page = page
            case .item(let id): state.show(id)
            case nil: break
            }
        }) {
            if state.query.isEmpty {
                ForEach(SettingsPage.allCases, id: \.self) { page in
                    Label { Text(page.title) } icon: { SettingsIcon(symbol: page.symbol, color: page.color) }.tag(Entry.page(page))
                }
            } else {
                ForEach(found) { item in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).lineLimit(2)
                            Text(item.page.title).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    } icon: {
                        SettingsIcon(symbol: item.page.symbol, color: item.page.color)
                    }
                    .tag(Entry.item(item.id))
                }
            }
        }
        .overlay {
            if !state.query.isEmpty, found.isEmpty { Text("No settings for “\(state.query)”").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() }
        }
        .searchable(text: $state.query, placement: .sidebar, prompt: "Search")
    }
}

/// The settings pages, in the sidebar's order.
enum SettingsPage: CaseIterable {
    case island, toolbox, motion, appearance, companion, agents, nowPlaying, activities, quickLine, liltlets, shortcuts, general, backup, automation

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
        case .quickLine: "Quick Line"
        case .liltlets: "Liltlets"
        case .shortcuts: "Shortcuts"
        case .general: "General"
        case .backup: "Backup"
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
        case .quickLine: "character.cursor.ibeam"
        case .liltlets: LiltletManifest.defaultSymbol
        case .shortcuts: "command"
        case .general: "gearshape.fill"
        case .backup: "arrow.up.arrow.down"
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
        case .quickLine: .mint
        case .liltlets: .teal
        case .shortcuts: .brown
        case .general: .gray
        case .backup: .cyan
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
