import AppKit
import Foundation
import LiltCore
import Observation

/// User settings, stored in UserDefaults under stable keys. The settings window edits this
/// object; the app delegate turns changes into reducer behaviour and motion.
@MainActor @Observable
final class Preferences {
    enum Key: String {
        case expandOnHover, hoverDelay, collapseDelay, haptics, soundsEnabled, uiSoundsEnabled, soundVolume, motionPreset, reduceMotion, swipeGestures, swipeBetweenPages
        case dualBubbles, autoDuo, stepAside, guardsTopEdge
        case hudsInFullscreen, hideInFullscreen, replaceSystemHUD, showMenuBarIcon, visualizer
        case shakeForTray, shakeSensitivity, openShelfOnApproach
        case nowPlayingPeeks, looksUpLyrics, lyricsServer, ignoredPlayers, pausedLinger, batteryMoments, volumeHUD, brightnessHUD, drives, audioOutputChanges, upcomingEvents, timerSound
        case surfaceStyle, accentMode, accentColor, ambientGlow, progressLine, openSize, shortcut
        case showCompanion, companionSkin, companionTracksPointer, agentHooksEnabled, clipboardHistory
        case vitals, heatWarning
        case welcomeSeen, placesToLeave
        case playsTurns
        case debugInterface = "LiltDebugInterface"
    }

    private let defaults: UserDefaults
    /// Called after any setting changes, so the app can apply it at once.
    @ObservationIgnored var onChange: (() -> Void)?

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
    var batteryMoments: Bool { didSet { save(.batteryMoments, batteryMoments) } }
    var volumeHUD: Bool { didSet { save(.volumeHUD, volumeHUD) } }
    var brightnessHUD: Bool { didSet { save(.brightnessHUD, brightnessHUD) } }
    var drives: Bool { didSet { save(.drives, drives) } }
    var audioOutputChanges: Bool { didSet { save(.audioOutputChanges, audioOutputChanges) } }
    /// Off by default; turning it on asks for calendar access.
    var upcomingEvents: Bool { didSet { save(.upcomingEvents, upcomingEvents) } }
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
    /// Opens and closes the island from any app; nil for none.
    var shortcut: IslandShortcut? { didSet { save(.shortcut, shortcut?.stored ?? "none") } }
    var showCompanion: Bool { didSet { save(.showCompanion, showCompanion) } }
    var companionSkin: String { didSet { save(.companionSkin, companionSkin) } }
    var companionTracksPointer: Bool { didSet { save(.companionTracksPointer, companionTracksPointer) } }
    var agentHooksEnabled: Bool { didSet { save(.agentHooksEnabled, agentHooksEnabled) } }
    var clipboardHistory: Bool { didSet { save(.clipboardHistory, clipboardHistory) } }
    var vitals: Bool { didSet { save(.vitals, vitals) } }
    var heatWarning: Bool { didSet { save(.heatWarning, heatWarning) } }
    let debugInterface: Bool
    /// Nothing is stored yet, by this Lilt or an earlier one. 1.0.0 stored a setting or the shelf
    /// (`shelfPaths`) only once the user changed it, so whoever changed nothing there counts as new.
    let isFirstLaunch: Bool

    func ignorePlayer(_ bundleID: String) {
        if !ignoredPlayers.contains(bundleID) { ignoredPlayers.append(bundleID) }
    }

    init(defaults: UserDefaults = .standard, macReducesMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        self.defaults = defaults
        self.macReducesMotion = macReducesMotion
        // The stored values alone, without the fallbacks below and what the command line sets.
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        isFirstLaunch = defaults.persistentDomain(forName: domain)?.isEmpty ?? true
        defaults.register(defaults: [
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
            Key.openShelfOnApproach.rawValue: true,
            Key.nowPlayingPeeks.rawValue: true,
            Key.looksUpLyrics.rawValue: false,
            Key.lyricsServer.rawValue: LyricsLibrary.defaultServer,
            Key.pausedLinger.rawValue: NowPlayingRules().pausedLinger,
            Key.batteryMoments.rawValue: true,
            Key.volumeHUD.rawValue: true,
            Key.brightnessHUD.rawValue: true,
            Key.drives.rawValue: true,
            Key.audioOutputChanges.rawValue: true,
            Key.upcomingEvents.rawValue: false,
            Key.timerSound.rawValue: true,
            Key.surfaceStyle.rawValue: SurfaceStyle.black.rawValue,
            Key.accentMode.rawValue: AccentMode.artwork.rawValue,
            Key.accentColor.rawValue: Self.defaultAccentHex,
            Key.ambientGlow.rawValue: true,
            Key.progressLine.rawValue: false,
            Key.openSize.rawValue: OpenSize.standard.rawValue,
            Key.showCompanion.rawValue: true,
            Key.companionSkin.rawValue: CompanionSkin.obsidian.rawValue,
            Key.companionTracksPointer.rawValue: true,
            Key.agentHooksEnabled.rawValue: true,
            Key.clipboardHistory.rawValue: true,
            Key.vitals.rawValue: true,
            Key.heatWarning.rawValue: true,
            Key.debugInterface.rawValue: false,
        ])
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
        openShelfOnApproach = defaults.bool(forKey: Key.openShelfOnApproach.rawValue)
        nowPlayingPeeks = defaults.bool(forKey: Key.nowPlayingPeeks.rawValue)
        looksUpLyrics = defaults.bool(forKey: Key.looksUpLyrics.rawValue)
        lyricsServer = defaults.string(forKey: Key.lyricsServer.rawValue).flatMap(URL.init(string:)) ?? URL(string: LyricsLibrary.defaultServer)!
        ignoredPlayers = defaults.stringArray(forKey: Key.ignoredPlayers.rawValue) ?? []
        let linger = defaults.double(forKey: Key.pausedLinger.rawValue)
        pausedLinger = NowPlayingRules.pausedLingers.contains(linger) ? linger : NowPlayingRules().pausedLinger
        batteryMoments = defaults.bool(forKey: Key.batteryMoments.rawValue)
        volumeHUD = defaults.bool(forKey: Key.volumeHUD.rawValue)
        brightnessHUD = defaults.bool(forKey: Key.brightnessHUD.rawValue)
        drives = defaults.bool(forKey: Key.drives.rawValue)
        audioOutputChanges = defaults.bool(forKey: Key.audioOutputChanges.rawValue)
        upcomingEvents = defaults.bool(forKey: Key.upcomingEvents.rawValue)
        timerSound = defaults.bool(forKey: Key.timerSound.rawValue)
        surfaceStyle = defaults.string(forKey: Key.surfaceStyle.rawValue) ?? SurfaceStyle.black.rawValue
        accentMode = defaults.string(forKey: Key.accentMode.rawValue) ?? AccentMode.artwork.rawValue
        accentHex = defaults.string(forKey: Key.accentColor.rawValue) ?? Self.defaultAccentHex
        ambientGlow = defaults.bool(forKey: Key.ambientGlow.rawValue)
        progressLine = defaults.bool(forKey: Key.progressLine.rawValue)
        openSizeName = defaults.string(forKey: Key.openSize.rawValue) ?? OpenSize.standard.rawValue
        shortcut = defaults.string(forKey: Key.shortcut.rawValue).flatMap(IslandShortcut.init(stored:))
        showCompanion = defaults.bool(forKey: Key.showCompanion.rawValue)
        companionSkin = defaults.string(forKey: Key.companionSkin.rawValue) ?? CompanionSkin.obsidian.rawValue
        companionTracksPointer = defaults.bool(forKey: Key.companionTracksPointer.rawValue)
        agentHooksEnabled = defaults.bool(forKey: Key.agentHooksEnabled.rawValue)
        clipboardHistory = defaults.bool(forKey: Key.clipboardHistory.rawValue)
        vitals = defaults.bool(forKey: Key.vitals.rawValue)
        heatWarning = defaults.bool(forKey: Key.heatWarning.rawValue)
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

    /// The settings the reducer needs, and whether VoiceOver is on now.
    var behavior: IslandBehavior {
        let range = IslandBehavior.hoverDelayRange
        return IslandBehavior(expandOnHover: expandOnHover, hoverDelay: max(range.lowerBound, min(range.upperBound, hoverDelay)),
                              collapseDelay: max(0.1, min(3, collapseDelay)), haptics: haptics,
                              hudsInFullscreen: hudsInFullscreen, swipeGestures: swipeGestures,
                              swipeBetweenPages: swipeBetweenPages, voiceOver: NSWorkspace.shared.isVoiceOverEnabled,
                              dualBubbles: dualBubbles, autoDuo: autoDuo,
                              stepAside: StepAsideKey(rawValue: stepAside) ?? .none, guardsTopEdge: guardsTopEdge)
    }

    var dragOptions: DragWatcher.Options {
        DragWatcher.Options(shake: shakeForTray, sensitivity: ShakeSensitivity(rawValue: shakeSensitivity) ?? .medium,
                            approach: openShelfOnApproach)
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
        onChange?()
    }
}
