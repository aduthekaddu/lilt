import AppKit
import Foundation
import LiltCore
import Observation

/// User settings, stored in UserDefaults under stable keys. The settings window edits this
/// object; the app delegate turns changes into reducer behaviour and motion.
@MainActor @Observable
final class Preferences {
    enum Key: String {
        case expandOnHover, hoverDelay, collapseDelay, haptics, motionPreset, reduceMotion
        case hudsInFullscreen, hideInFullscreen, replaceSystemHUD, showMenuBarIcon, visualizer
        case shakeForTray, shakeSensitivity, openShelfOnApproach
        case debugInterface = "LiltDebugInterface"
    }

    private let defaults: UserDefaults
    /// Called after any setting changes, so the app can apply it at once.
    @ObservationIgnored var onChange: (() -> Void)?

    var expandOnHover: Bool { didSet { save(.expandOnHover, expandOnHover) } }
    var hoverDelay: Double { didSet { save(.hoverDelay, hoverDelay) } }
    var collapseDelay: Double { didSet { save(.collapseDelay, collapseDelay) } }
    var haptics: Bool { didSet { save(.haptics, haptics) } }
    var motionPresetName: String { didSet { save(.motionPreset, motionPresetName) } }
    var reduceMotion: Bool { didSet { save(.reduceMotion, reduceMotion) } }
    var hideInFullscreen: Bool { didSet { save(.hideInFullscreen, hideInFullscreen) } }
    var hudsInFullscreen: Bool { didSet { save(.hudsInFullscreen, hudsInFullscreen) } }
    var replaceSystemHUD: Bool { didSet { save(.replaceSystemHUD, replaceSystemHUD) } }
    var showMenuBarIcon: Bool { didSet { save(.showMenuBarIcon, showMenuBarIcon) } }
    /// "auto" (smooth on power, stepped on battery), "smooth", "stepped" or "still".
    var visualizer: String { didSet { save(.visualizer, visualizer) } }
    var shakeForTray: Bool { didSet { save(.shakeForTray, shakeForTray) } }
    /// A `ShakeSensitivity` raw value.
    var shakeSensitivity: String { didSet { save(.shakeSensitivity, shakeSensitivity) } }
    var openShelfOnApproach: Bool { didSet { save(.openShelfOnApproach, openShelfOnApproach) } }
    let debugInterface: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.expandOnHover.rawValue: true,
            Key.hoverDelay.rawValue: 0.22,
            Key.collapseDelay.rawValue: 0.3,
            Key.haptics.rawValue: true,
            Key.motionPreset.rawValue: MotionPreset.balanced.name,
            Key.reduceMotion.rawValue: false,
            Key.hideInFullscreen.rawValue: true,
            Key.hudsInFullscreen.rawValue: true,
            Key.replaceSystemHUD.rawValue: true,
            Key.showMenuBarIcon.rawValue: true,
            Key.visualizer.rawValue: "auto",
            Key.shakeForTray.rawValue: true,
            Key.shakeSensitivity.rawValue: ShakeSensitivity.medium.rawValue,
            Key.openShelfOnApproach.rawValue: true,
            Key.debugInterface.rawValue: false,
        ])
        expandOnHover = defaults.bool(forKey: Key.expandOnHover.rawValue)
        hoverDelay = defaults.double(forKey: Key.hoverDelay.rawValue)
        collapseDelay = defaults.double(forKey: Key.collapseDelay.rawValue)
        haptics = defaults.bool(forKey: Key.haptics.rawValue)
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
        debugInterface = defaults.bool(forKey: Key.debugInterface.rawValue)
    }

    var behavior: IslandBehavior {
        IslandBehavior(expandOnHover: expandOnHover, hoverDelay: max(0, min(2, hoverDelay)),
                       collapseDelay: max(0.1, min(3, collapseDelay)), haptics: haptics,
                       hudsInFullscreen: hudsInFullscreen)
    }

    var dragOptions: DragWatcher.Options {
        DragWatcher.Options(shake: shakeForTray, sensitivity: ShakeSensitivity(rawValue: shakeSensitivity) ?? .medium,
                            approach: openShelfOnApproach)
    }

    /// Lilt's own toggle, or the system's Reduce Motion setting.
    var motion: MotionSystem {
        let preset = MotionPreset.all.first { $0.name == motionPresetName } ?? .balanced
        return MotionSystem(preset: preset, reduceMotion: reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func save(_ key: Key, _ value: Any) {
        defaults.set(value, forKey: key.rawValue)
        onChange?()
    }
}
