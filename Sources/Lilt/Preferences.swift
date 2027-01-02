import AppKit
import Foundation
import LiltCore
import Observation

/// User settings, stored in UserDefaults under stable keys. The settings window edits this
/// object; the app delegate turns changes into reducer behaviour and motion.
@MainActor @Observable
final class Preferences {
    enum Key: String, CaseIterable {
        case expandOnHover, hoverDelay, collapseDelay, haptics, soundsEnabled, uiSoundsEnabled, soundVolume, motionPreset, reduceMotion, swipeGestures, swipeBetweenPages
        case dualBubbles, autoDuo, stepAside, guardsTopEdge
        case hudsInFullscreen, hideInFullscreen, replaceSystemHUD, showMenuBarIcon, visualizer
        case shakeForTray, shakeSensitivity, trayKey, openShelfOnApproach
        case nowPlayingPeeks, looksUpLyrics, lyricsServer, ignoredPlayers, pausedLinger, timerSound
        case surfaceStyle, accentMode, accentColor, ambientGlow, progressLine, openSize, menuBarBackdrop, menuBarRoundedCorners
        case showCompanion, companionSkin, companionTracksPointer
        case welcomeSeen, placesToLeave
        case playsTurns
        case debugInterface = "LiltDebugInterface"

        /// What is in no backup: what Lilt remembers for itself on this Mac, and the leave to ask a server for lyrics.
        /// A file must not give that for the person at the other Mac.
        var isKeptToItself: Bool { [.welcomeSeen, .placesToLeave, .debugInterface, .looksUpLyrics, .lyricsServer].contains(self) }
    }

    private let defaults: UserDefaults
    /// Called after any setting changes, so the app can apply it at once.
    @ObservationIgnored var onChange: (() -> Void)?

    /// Which parts of Lilt are on, and how their pages and Home are arranged.
    var toolbox: Toolbox {
        didSet {
            let keys = toolbox.keysChanged(from: oldValue)
            guard !keys.isEmpty else { return }
            let stored = toolbox.stored
            for key in keys { defaults.set(stored[key], forKey: key) }
            changed()
        }
    }

    /// Whether a part is on.
    subscript(part: LiltPart) -> Bool {
        get { toolbox.isOn(part) }
        set { toolbox.set(part, on: newValue) }
    }

    var expandOnHover: Bool { didSet { save(.expandOnHover, expandOnHover) } }
    var hoverDelay: Double { didSet { save(.hoverDelay, hoverDelay) } }
    var collapseDelay: Double { didSet { save(.collapseDelay, collapseDelay) } }
    var haptics: Bool { didSet { save(.haptics, haptics) } }
    var soundsEnabled: Bool { didSet { save(.soundsEnabled, soundsEnabled) } }
    var uiSoundsEnabled: Bool { didSet { save(.uiSoundsEnabled, uiSoundsEnabled) } }
    var soundVolume: Double { didSet { save(.soundVolume, soundVolume) } }
    /// The last bars of an agent's turn play in place of the chime when it ends.
    var playsTurns: Bool { didSet { save(.playsTurns, playsTurns) } }
    var swipeGestures: Bool { didSet { save(.swipeGestures, swipeGestures) } }
    var swipeBetweenPages: Bool { didSet { save(.swipeBetweenPages, swipeBetweenPages) } }
    var dualBubbles: Bool { didSet { save(.dualBubbles, dualBubbles) } }
    var autoDuo: Bool { didSet { save(.autoDuo, autoDuo) } }
    /// A `StepAsideKey` raw value.
    var stepAside: String { didSet { save(.stepAside, stepAside) } }
    var guardsTopEdge: Bool { didSet { save(.guardsTopEdge, guardsTopEdge) } }
    var motionPresetName: String { didSet { save(.motionPreset, motionPresetName) } }
    var reduceMotion: Bool { didSet { save(.reduceMotion, reduceMotion) } }
    /// The Mac's own Reduce Motion setting, which the app keeps up to date here. Never stored.
    var macReducesMotion: Bool
    var hideInFullscreen: Bool { didSet { save(.hideInFullscreen, hideInFullscreen) } }
    var hudsInFullscreen: Bool { didSet { save(.hudsInFullscreen, hudsInFullscreen) } }
    /// Take over the volume and brightness keys (needs Accessibility). Off unless the user opts in.
    var replaceSystemHUD: Bool { didSet { save(.replaceSystemHUD, replaceSystemHUD) } }
    var showMenuBarIcon: Bool { didSet { save(.showMenuBarIcon, showMenuBarIcon) } }
    /// "auto" (efficient on power, still in Low Power Mode), "smooth", "ticked" or "still".
    var visualizer: String { didSet { save(.visualizer, visualizer) } }
    var shakeForTray: Bool { didSet { save(.shakeForTray, shakeForTray) } }
    /// A `ShakeSensitivity` raw value.
    var shakeSensitivity: String { didSet { save(.shakeSensitivity, shakeSensitivity) } }
    /// A `TrayKey` raw value: the key that opens the tray when it is held during a file drag.
    var trayKey: String { didSet { save(.trayKey, trayKey) } }
    var openShelfOnApproach: Bool { didSet { save(.openShelfOnApproach, openShelfOnApproach) } }
    var nowPlayingPeeks: Bool { didSet { save(.nowPlayingPeeks, nowPlayingPeeks) } }
    /// Whether Lilt may ask the lyrics server about songs. Off until the user allows it.
    var looksUpLyrics: Bool { didSet { save(.looksUpLyrics, looksUpLyrics) } }
    /// Where the words come from. Any server with the API of lrclib.net will do.
    let lyricsServer: URL
    /// Bundle identifiers of the apps whose tracks and videos never show, in the order they were added.
    var ignoredPlayers: [String] { didSet { save(.ignoredPlayers, ignoredPlayers) } }
    /// One of `NowPlayingRules.pausedLingers`.
    var pausedLinger: Double { didSet { save(.pausedLinger, pausedLinger) } }
    var timerSound: Bool { didSet { save(.timerSound, timerSound) } }
    /// Why upcoming events are off when the user wanted them on (access denied). Not saved.
    var calendarNote: String?
    /// A `SurfaceStyle` raw value.
    var surfaceStyle: String { didSet { save(.surfaceStyle, surfaceStyle) } }
    /// An `AccentMode` raw value.
    var accentMode: String { didSet { save(.accentMode, accentMode) } }
    /// The fixed accent as `#RRGGBB`.
    var accentHex: String { didSet { save(.accentColor, accentHex) } }
    /// Subtle activity-tinted specular rim on the open and peeking island.
    var ambientGlow: Bool { didSet { save(.ambientGlow, ambientGlow) } }
    var progressLine: Bool { didSet { save(.progressLine, progressLine) } }
    /// An `OpenSize` raw value.
    var openSizeName: String { didSet { save(.openSize, openSizeName) } }
    /// A `MenuBarBackdropStyle` raw value. Off by default.
    var menuBarBackdrop: String { didSet { save(.menuBarBackdrop, menuBarBackdrop) } }
    /// Draws continuous-curvature rounded top viewport corners below the menu bar backdrop.
    var menuBarRoundedCorners: Bool { didSet { save(.menuBarRoundedCorners, menuBarRoundedCorners) } }
    /// What the user can do with the keyboard from any app.
    var shortcuts: Shortcuts {
        didSet {
            guard shortcuts != oldValue else { return }
            for action in ShortcutAction.allCases where shortcuts[action] != oldValue[action] {
                defaults.set(shortcuts[action]?.stored ?? Self.noShortcut, forKey: action.key)
            }
            changed()
        }
    }
    private static let noShortcut = "none"
    var showCompanion: Bool { didSet { save(.showCompanion, showCompanion) } }
    var companionSkin: String { didSet { save(.companionSkin, companionSkin) } }
    var companionTracksPointer: Bool { didSet { save(.companionTracksPointer, companionTracksPointer) } }
    let debugInterface: Bool
    /// Nothing is stored yet, by this Lilt or an earlier one. 1.0.0 stored a setting or the shelf
    /// (`shelfPaths`) only once the user changed it, so whoever changed nothing there counts as new.
    let isFirstLaunch: Bool

    func ignorePlayer(_ bundleID: String) {
        if !ignoredPlayers.contains(bundleID) { ignoredPlayers.append(bundleID) }
    }

    /// What every setting is until the user changes it. One that is not here is an empty list, or no shortcut.
    static let firstValues: [String: Any] = {
        var values: [String: Any] = [
            Key.expandOnHover.rawValue: true,
            Key.hoverDelay.rawValue: IslandBehavior().hoverDelay,
            Key.collapseDelay.rawValue: 0.3,
            Key.haptics.rawValue: true,
            Key.soundsEnabled.rawValue: true,
            Key.uiSoundsEnabled.rawValue: true,
            Key.soundVolume.rawValue: 0.25,
            Key.playsTurns.rawValue: false,
            Key.swipeGestures.rawValue: true,
            Key.swipeBetweenPages.rawValue: true,
            Key.dualBubbles.rawValue: true,
            Key.autoDuo.rawValue: false,
            Key.stepAside.rawValue: StepAsideKey.none.rawValue,
            Key.guardsTopEdge.rawValue: false,
            Key.motionPreset.rawValue: MotionPreset.balanced.name,
            Key.reduceMotion.rawValue: false,
            Key.hideInFullscreen.rawValue: true,
            Key.hudsInFullscreen.rawValue: true,
            Key.replaceSystemHUD.rawValue: false,
            Key.showMenuBarIcon.rawValue: true,
            Key.visualizer.rawValue: "auto",
            Key.shakeForTray.rawValue: true,
            Key.shakeSensitivity.rawValue: ShakeSensitivity.medium.rawValue,
            Key.trayKey.rawValue: TrayKey.none.rawValue,
            Key.openShelfOnApproach.rawValue: true,
            Key.nowPlayingPeeks.rawValue: true,
            Key.looksUpLyrics.rawValue: false,
            Key.lyricsServer.rawValue: LyricsLibrary.defaultServer,
            Key.pausedLinger.rawValue: NowPlayingRules().pausedLinger,
            Key.timerSound.rawValue: true,
            Key.surfaceStyle.rawValue: SurfaceStyle.black.rawValue,
            Key.accentMode.rawValue: AccentMode.artwork.rawValue,
            Key.accentColor.rawValue: Preferences.defaultAccentHex,
            Key.ambientGlow.rawValue: true,
            Key.progressLine.rawValue: false,
            Key.openSize.rawValue: OpenSize.standard.rawValue,
            Key.menuBarBackdrop.rawValue: MenuBarBackdropStyle.off.rawValue,
            Key.menuBarRoundedCorners.rawValue: true,
            Key.showCompanion.rawValue: true,
            Key.companionSkin.rawValue: CompanionSkin.obsidian.rawValue,
            Key.companionTracksPointer.rawValue: true,
            Key.debugInterface.rawValue: false,
        ]
        for part in LiltPart.allCases { values[part.key] = part.isOnAtFirst }
        return values
    }()

    init(defaults: UserDefaults = .standard, macReducesMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        self.defaults = defaults
        self.macReducesMotion = macReducesMotion
        // The stored values alone, without the fallbacks below and what the command line sets.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        isFirstLaunch = defaults.persistentDomain(forName: domain)?.isEmpty ?? true
        defaults.register(defaults: Self.firstValues)
        toolbox = Toolbox(isOn: { defaults.bool(forKey: $0.key) }, order: defaults.stringArray(forKey: Toolbox.orderKey) ?? [],
                          hidden: defaults.stringArray(forKey: Toolbox.hiddenKey) ?? [], tools: defaults.stringArray(forKey: Toolbox.toolsKey))
        expandOnHover = defaults.bool(forKey: Key.expandOnHover.rawValue)
        // Earlier versions allowed shorter delays; bring a saved value into today's range.
        let delayRange = IslandBehavior.hoverDelayRange
        hoverDelay = min(delayRange.upperBound, max(delayRange.lowerBound, defaults.double(forKey: Key.hoverDelay.rawValue)))
        collapseDelay = defaults.double(forKey: Key.collapseDelay.rawValue)
        haptics = defaults.bool(forKey: Key.haptics.rawValue)
        soundsEnabled = defaults.bool(forKey: Key.soundsEnabled.rawValue)
        uiSoundsEnabled = defaults.bool(forKey: Key.uiSoundsEnabled.rawValue)
        soundVolume = min(0.8, max(0.05, defaults.double(forKey: Key.soundVolume.rawValue)))
        playsTurns = defaults.bool(forKey: Key.playsTurns.rawValue)
        swipeGestures = defaults.bool(forKey: Key.swipeGestures.rawValue)
        swipeBetweenPages = defaults.bool(forKey: Key.swipeBetweenPages.rawValue)
        dualBubbles = defaults.bool(forKey: Key.dualBubbles.rawValue)
        autoDuo = defaults.bool(forKey: Key.autoDuo.rawValue)
        stepAside = defaults.string(forKey: Key.stepAside.rawValue) ?? StepAsideKey.none.rawValue
        guardsTopEdge = defaults.bool(forKey: Key.guardsTopEdge.rawValue)
        motionPresetName = defaults.string(forKey: Key.motionPreset.rawValue) ?? MotionPreset.balanced.name
        reduceMotion = defaults.bool(forKey: Key.reduceMotion.rawValue)
        hideInFullscreen = defaults.bool(forKey: Key.hideInFullscreen.rawValue)
        hudsInFullscreen = defaults.bool(forKey: Key.hudsInFullscreen.rawValue)
        replaceSystemHUD = defaults.bool(forKey: Key.replaceSystemHUD.rawValue)
        showMenuBarIcon = defaults.bool(forKey: Key.showMenuBarIcon.rawValue)
        visualizer = defaults.string(forKey: Key.visualizer.rawValue) ?? "auto"
        shakeForTray = defaults.bool(forKey: Key.shakeForTray.rawValue)
        shakeSensitivity = defaults.string(forKey: Key.shakeSensitivity.rawValue) ?? ShakeSensitivity.medium.rawValue
        trayKey = defaults.string(forKey: Key.trayKey.rawValue) ?? TrayKey.none.rawValue
        openShelfOnApproach = defaults.bool(forKey: Key.openShelfOnApproach.rawValue)
        nowPlayingPeeks = defaults.bool(forKey: Key.nowPlayingPeeks.rawValue)
        looksUpLyrics = defaults.bool(forKey: Key.looksUpLyrics.rawValue)
        lyricsServer = defaults.string(forKey: Key.lyricsServer.rawValue).flatMap(URL.init(string:)) ?? URL(string: LyricsLibrary.defaultServer)!
        ignoredPlayers = defaults.stringArray(forKey: Key.ignoredPlayers.rawValue) ?? []
        let linger = defaults.double(forKey: Key.pausedLinger.rawValue)
        pausedLinger = NowPlayingRules.pausedLingers.contains(linger) ? linger : NowPlayingRules().pausedLinger
        timerSound = defaults.bool(forKey: Key.timerSound.rawValue)
        surfaceStyle = defaults.string(forKey: Key.surfaceStyle.rawValue) ?? SurfaceStyle.black.rawValue
        accentMode = defaults.string(forKey: Key.accentMode.rawValue) ?? AccentMode.artwork.rawValue
        accentHex = defaults.string(forKey: Key.accentColor.rawValue) ?? Self.defaultAccentHex
        ambientGlow = defaults.bool(forKey: Key.ambientGlow.rawValue)
        progressLine = defaults.bool(forKey: Key.progressLine.rawValue)
        openSizeName = defaults.string(forKey: Key.openSize.rawValue) ?? OpenSize.standard.rawValue
        menuBarBackdrop = defaults.string(forKey: Key.menuBarBackdrop.rawValue) ?? MenuBarBackdropStyle.off.rawValue
        menuBarRoundedCorners = defaults.bool(forKey: Key.menuBarRoundedCorners.rawValue)
        var recorded = Shortcuts()
        for action in ShortcutAction.allCases { recorded[action] = defaults.string(forKey: action.key).flatMap(IslandShortcut.init(stored:)) }
        shortcuts = recorded
        showCompanion = defaults.bool(forKey: Key.showCompanion.rawValue)
        companionSkin = defaults.string(forKey: Key.companionSkin.rawValue) ?? CompanionSkin.obsidian.rawValue
        companionTracksPointer = defaults.bool(forKey: Key.companionTracksPointer.rawValue)
        debugInterface = defaults.bool(forKey: Key.debugInterface.rawValue)
    }

    static let defaultAccentHex = ActivityColor(red: 0.36, green: 0.62, blue: 1).hex

    /// Glass only where the system has it; a glass choice synced from a newer system reads as black.
    var surface: SurfaceStyle {
        let style = SurfaceStyle(rawValue: surfaceStyle) ?? .black
        return style == .glass && !SurfaceStyle.glassAvailable ? .black : style
    }

    /// The fixed accent, or nil to follow the artwork.
    var fixedAccent: ActivityColor? {
        guard AccentMode(rawValue: accentMode) == .fixed else { return nil }
        return ActivityColor(hex: accentHex) ?? ActivityColor(hex: Self.defaultAccentHex)
    }

    var openSize: OpenSize { OpenSize(rawValue: openSizeName) ?? .standard }

    var menuBarBackdropStyle: MenuBarBackdropStyle { MenuBarBackdropStyle(rawValue: menuBarBackdrop) ?? .off }

    /// The tint fed to `.tinted` menu bar backdrop mode, shared by both the live panel and Settings preview.
    var menuBarBackdropAccent: ActivityColor? { fixedAccent ?? ActivityColor(hex: Self.defaultAccentHex) }

    /// The settings the reducer needs, and whether VoiceOver is on now.
    var behavior: IslandBehavior {
        let range = IslandBehavior.hoverDelayRange
        return IslandBehavior(expandOnHover: expandOnHover, hoverDelay: max(range.lowerBound, min(range.upperBound, hoverDelay)),
                              collapseDelay: max(0.1, min(3, collapseDelay)), haptics: haptics,
                              hudsInFullscreen: hudsInFullscreen, swipeGestures: swipeGestures,
                              swipeBetweenPages: swipeBetweenPages, voiceOver: NSWorkspace.shared.isVoiceOverEnabled,
                              dualBubbles: dualBubbles, autoDuo: autoDuo,
                              stepAside: StepAsideKey(rawValue: stepAside) ?? .none, guardsTopEdge: guardsTopEdge, toolbox: toolbox)
    }

    /// Without the shelf there is nowhere to keep a file, so no drag is followed.
    var dragOptions: DragWatcher.Options {
        let key = TrayKey(rawValue: trayKey) ?? TrayKey.none
        return DragWatcher.Options(shake: shakeForTray && self[.shelf], sensitivity: ShakeSensitivity(rawValue: shakeSensitivity) ?? .medium,
                                   approach: openShelfOnApproach && self[.shelf], trayKey: self[.shelf] ? key : TrayKey.none)
    }

    /// Lilt's own toggle, or the Mac's Reduce Motion setting.
    var motion: MotionSystem {
        let preset = MotionPreset.all.first { $0.name == motionPresetName } ?? .balanced
        return MotionSystem(preset: preset, reduceMotion: reduceMotion || macReducesMotion)
    }

    /// Called as the welcome starts, so quitting or crashing in the middle does not bring it back.
    func welcomeStarted() {
        defaults.set(true, forKey: Key.welcomeSeen.rawValue)
    }

    /// Whether Lilt has said that it should be moved out of `place` (`InstallPlace`).
    func saidToLeave(_ place: String) -> Bool { placesSaidToLeave.contains(place) }

    func storeSaidToLeave(_ place: String) {
        defaults.set(placesSaidToLeave + [place], forKey: Key.placesToLeave.rawValue)
    }

    private var placesSaidToLeave: [String] { defaults.stringArray(forKey: Key.placesToLeave.rawValue) ?? [] }

    private func save(_ key: Key, _ value: Any) {
        defaults.set(value, forKey: key.rawValue)
        changed()
    }

    /// Several changes the app hears of as one.
    @ObservationIgnored private var isChangingMany = false

    func applyingOnce(_ change: () -> Void) {
        isChangingMany = true
        change()
        isChangingMany = false
        changed()
    }

    private func changed() {
        if !isChangingMany { onChange?() }
    }
}
