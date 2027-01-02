import LiltCore
import SwiftUI

/// A control of the settings window, as the search finds it.
///
/// A control is listed here and marked with `.item(_:)` on its page. One that stores a setting has the setting's key as
/// its id. The tests look for both, so a setting cannot be added that the search does not know.
struct SettingsItem: Identifiable, Hashable {
    let id: String
    let page: SettingsPage
    /// The words the control itself shows.
    let title: String
    /// What else people may type to find it.
    let words: String

    private init(id: String, _ page: SettingsPage, _ title: String, _ words: String) {
        (self.id, self.page, self.title, self.words) = (id, page, title, words)
    }

    private init(key: Preferences.Key, _ page: SettingsPage, _ title: String, _ words: String) {
        self.init(id: key.rawValue, page, title, words)
    }

    static func withID(_ id: String) -> SettingsItem? { all.first { $0.id == id } }

    /// False for a control that this version of macOS has no use for.
    var isHere: Bool { id != Preferences.Key.surfaceStyle.rawValue || SurfaceStyle.glassAvailable }

    /// Those that `query` names, the best first.
    static func found(for query: String) -> [SettingsItem] {
        all.filter(\.isHere).compactMap { item in SettingsSearch.rank(query, title: item.title, words: item.words, page: item.page.title).map { (item, $0) } }
            .enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map { $0.element.0 }
    }

    static let all: [SettingsItem] = controls + parts + shortcuts

    private static let parts = LiltPart.allCases.map { SettingsItem(id: $0.key, .toolbox, $0.title, "turn off on disable module \($0.words)") }
    private static let shortcuts = ShortcutAction.allCases.map { SettingsItem(id: $0.key, .shortcuts, $0.title, "keyboard shortcut hotkey keys global") }
    private static let controls: [SettingsItem] = [
        SettingsItem(key: .expandOnHover, .island, "Open when the pointer rests on the notch", "hover mouse expand"),
        SettingsItem(key: .hoverDelay, .island, "Rest before opening", "hover delay time seconds"),
        SettingsItem(key: .collapseDelay, .island, "Wait before closing", "collapse delay time seconds"),
        SettingsItem(key: .swipeGestures, .island, "Swipe down with two fingers to open, up to close", "trackpad gesture scroll"),
        SettingsItem(key: .swipeBetweenPages, .island, "Swipe sideways to change pages, up or down to change agents", "trackpad gesture scroll"),
        SettingsItem(key: .dualBubbles, .island, "Show a third live activity beside the left wing", "bubble left"),
        SettingsItem(key: .autoDuo, .island, "Open in Duo split view when two activities run", "side by side two"),
        SettingsItem(key: .haptics, .island, "Haptic feedback", "vibration trackpad tick"),
        SettingsItem(key: .captureHiding, .island, "In pictures and calls, others see", "screenshots screen sharing recording capture hide private privacy"),
        SettingsItem(key: .stepAside, .island, "Step aside while I hold", "hide key modifier option control command click menu bar under"),
        SettingsItem(key: .guardsTopEdge, .island, "Rest longer after the pointer hits the top of the screen", "hover browser tabs by accident edge"),
        SettingsItem(key: .shakeForTray, .island, "Shake while dragging to open a tray", "files drop airdrop"),
        SettingsItem(key: .shakeSensitivity, .island, "Shake sensitivity", "tray drag"),
        SettingsItem(key: .trayKey, .island, "Hold while dragging to open a tray", "key modifier option shift control command files drop accessibility"),
        SettingsItem(key: .openShelfOnApproach, .island, "Open the shelf when a drag comes near the notch", "files drop"),
        SettingsItem(key: .soundsEnabled, .island, "Tactile sounds", "audio mute quiet"),
        SettingsItem(key: .uiSoundsEnabled, .island, "Interface clicks and opens", "audio sound mute"),
        SettingsItem(key: .playsTurns, .island, "End an agent's turn with its own tune", "audio sound music claude codex cursor finish chime"),
        SettingsItem(key: .soundVolume, .island, "Volume", "sound loud quiet"),
        SettingsItem(id: "customSounds", .island, "Open Sounds Folder", "reload custom wav mp3 replace"),
        SettingsItem(key: .hideInFullscreen, .island, "Hide activities in fullscreen apps", "full screen video game movie"),
        SettingsItem(key: .hudsInFullscreen, .island, "Keep volume and brightness HUDs", "full screen"),
        SettingsItem(key: .motionPreset, .motion, "Character", "animation spring bounce speed fast slow gentle snappy playful"),
        SettingsItem(key: .reduceMotion, .motion, "Reduce motion", "animation accessibility calm"),
        SettingsItem(key: .surfaceStyle, .appearance, "Surface", "glass liquid transparent black theme"),
        SettingsItem(key: .openSize, .appearance, "Open size", "large small compact bigger scale"),
        SettingsItem(key: .accentMode, .appearance, "Accent", "color colour tint artwork theme"),
        SettingsItem(key: .accentColor, .appearance, "Color", "colour accent tint"),
        SettingsItem(key: .ambientGlow, .appearance, "Ambient rim glow", "light edge shine"),
        SettingsItem(key: .progressLine, .appearance, "Progress line on the closed island", "song timer bar"),
        SettingsItem(key: .showCompanion, .companion, "Show Pip in the island", "mascot face character pet"),
        SettingsItem(key: .companionTracksPointer, .companion, "Follow the pointer with its eyes", "pip look mouse gaze"),
        SettingsItem(key: .companionSkin, .companion, "Skin", "pip color colour mascot"),
        SettingsItem(id: "agents", .agents, "Agents on this Mac", "claude code codex cursor copilot gemini opencode connect hooks show claude's plan limits and memory context usage"),
        SettingsItem(key: .nowPlayingPeeks, .nowPlaying, "Show each new track as it starts", "song music peek popup notification"),
        SettingsItem(key: .visualizer, .nowPlaying, "Visualizer", "bars music animation energy battery"),
        SettingsItem(key: .pausedLinger, .nowPlaying, "Keep a paused track", "music pause stay time"),
        SettingsItem(key: .looksUpLyrics, .nowPlaying, "Look up lyrics", "words text sing karaoke song lrclib internet network privacy"),
        SettingsItem(id: "mediaHelper", .nowPlaying, "Media helper", "restart music not showing stuck broken fix"),
        SettingsItem(key: .ignoredPlayers, .nowPlaying, "Apps that never show", "browser block ignore music video"),
        SettingsItem(key: .timerSound, .activities, "Play a sound when a timer finishes", "alarm ring audio"),
        SettingsItem(key: .replaceSystemHUD, .activities, "Replace the system volume and brightness HUD", "overlay osd accessibility keys"),
        SettingsItem(id: "snippets", .quickLine, "Add Snippet", "quick line text signature address expand copy snippets"),
        SettingsItem(id: "commands", .quickLine, "Add Command", "quick line shell script terminal run commands"),
        SettingsItem(id: "answers", .quickLine, "Recent answers", "quick line calculator sums tape history clear"),
        SettingsItem(id: "liltletList", .liltlets, "Liltlets on this Mac", "liltlets plugin plugins extension extensions add-on addon module install world clock connection"),
        SettingsItem(id: "liltletCommand", .liltlets, "Make one", "liltlets plugin extension develop write script sdk"),
        SettingsItem(id: "login", .general, "Open Lilt at login", "start launch startup boot automatically"),
        SettingsItem(key: .showMenuBarIcon, .general, "Show the menu bar icon", "status item hide"),
        SettingsItem(id: "footprint", .general, "Live footprint", "memory cpu energy battery ram usage"),
        SettingsItem(id: "about", .general, "About", "version license help bug report quit update"),
        SettingsItem(id: "backup", .backup, "Export Settings…", "import json file sync another mac save restore reset"),
        SettingsItem(id: "command", .automation, "Install the command", "lilt cli terminal script shell path"),
        SettingsItem(id: Toolbox.orderKey, .toolbox, "Pages", "order arrange move sort reorder"),
        SettingsItem(id: Toolbox.hiddenKey, .toolbox, "Hidden pages", "hide show eye button"),
        SettingsItem(id: Toolbox.toolsKey, .toolbox, "Tools on Home", "buttons widgets quick actions"),
    ]
}

extension LiltPart {
    /// What else somebody may call it.
    fileprivate var words: String {
        switch self {
        case .nowPlaying: "music song media player spotify video"
        case .timers: "pomodoro focus countdown alarm"
        case .agents: "ai claude codex"
        case .calendar: "calendar meeting join zoom appointments"
        case .scripts: "cli command automation shortcuts"
        case .stayAwake: "caffeine sleep display amphetamine"
        case .shelf: "files drop tray"
        case .clipboard: "copy paste history scratchpad"
        case .liltlets: "plugin plugins extension extensions add-on addon community"
        case .vitals: "cpu processor memory ram gpu graphics network activity monitor busy stats"
        case .battery: "charging power low"
        case .heat: "hot temperature thermal fan slow warning"
        case .drives: "usb disk eject external"
        case .audioOutput: "airpods speakers headphones sound"
        case .volume: "hud sound loud"
        case .brightness: "hud display screen dim"
        }
    }
}

// MARK: - Where it is

private struct FoundItemKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The control the user was just led to.
    var foundItem: String? {
        get { self[FoundItemKey.self] }
        set { self[FoundItemKey.self] = newValue }
    }
}

/// The ids of the controls on a page, for the tests.
struct SettingsItemsKey: PreferenceKey {
    static let defaultValue: Set<String> = []
    static func reduce(value: inout Set<String>, nextValue: () -> Set<String>) { value.formUnion(nextValue()) }
}

extension View {
    /// Where the search leads for this item. It lights up for a moment when it does.
    func item(_ id: String) -> some View { modifier(ItemPlace(id: id)) }
    func item(_ key: Preferences.Key) -> some View { item(key.rawValue) }
}

private struct ItemPlace: ViewModifier {
    let id: String
    @Environment(\.foundItem) private var found

    func body(content: Content) -> some View {
        content
            .background { ItemLight(isLit: found == id) }
            .id(id)
            .preference(key: SettingsItemsKey.self, value: [id])
    }
}

/// The light behind a control that was just found.
struct ItemLight: View {
    let isLit: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.accentColor.opacity(isLit ? 0.22 : 0))
            .padding(.horizontal, -7)
            .padding(.vertical, -5)
            .animation(.easeOut(duration: isLit ? 0.15 : 0.5), value: isLit)
            .accessibilityHidden(true)
    }
}
