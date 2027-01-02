import Foundation
import LiltCore

/// The settings by name, to write them to a file and to take them from one.
extension Preferences {
    /// One setting in a backup.
    struct Entry {
        let key: String
        let read: @MainActor (Preferences) -> SettingsBackup.Value
        /// Returns false for a value the setting cannot have, and changes nothing then.
        let write: @MainActor (Preferences, SettingsBackup.Value) -> Bool
    }

    /// What a restored backup did.
    struct Restored: Equatable {
        var count = 0
        /// The settings this version does not know, or whose value it cannot use. They stayed as they were.
        var leftOut: [String] = []
        /// Undo restores just the entries whose values changed.
        var before = SettingsBackup(app: "", settings: [:])
    }

    /// Nothing in here says anything about this Mac or its user. What Lilt remembers for itself, such as the
    /// welcome it has shown, and the leave to look up lyrics stay out (`Key.isKeptToItself`).
    static let entries: [Entry] = controls + parts + arrangement + shortcutEntries

    private static let controls: [Entry] = [
        flag(.expandOnHover, \.expandOnHover),
        number(.hoverDelay, \.hoverDelay) { IslandBehavior.hoverDelayRange.contains($0) },
        number(.collapseDelay, \.collapseDelay) { (0.1...3).contains($0) },
        flag(.haptics, \.haptics),
        flag(.soundsEnabled, \.soundsEnabled),
        flag(.uiSoundsEnabled, \.uiSoundsEnabled),
        flag(.playsTurns, \.playsTurns),
        number(.soundVolume, \.soundVolume) { (0.05...0.8).contains($0) },
        text(.motionPreset, \.motionPresetName) { MotionPreset.all.map(\.name).contains($0) },
        flag(.reduceMotion, \.reduceMotion),
        flag(.swipeGestures, \.swipeGestures),
        flag(.swipeBetweenPages, \.swipeBetweenPages),
        flag(.dualBubbles, \.dualBubbles),
        flag(.autoDuo, \.autoDuo),
        text(.stepAside, \.stepAside) { StepAsideKey(rawValue: $0) != nil },
        flag(.guardsTopEdge, \.guardsTopEdge),
        flag(.hudsInFullscreen, \.hudsInFullscreen),
        flag(.hideInFullscreen, \.hideInFullscreen),
        flag(.replaceSystemHUD, \.replaceSystemHUD),
        flag(.showMenuBarIcon, \.showMenuBarIcon),
        text(.visualizer, \.visualizer) { ["auto", "smooth", "ticked", "still"].contains($0) },
        flag(.shakeForTray, \.shakeForTray),
        text(.shakeSensitivity, \.shakeSensitivity) { ShakeSensitivity(rawValue: $0) != nil },
        text(.trayKey, \.trayKey) { TrayKey(rawValue: $0) != nil },
        flag(.openShelfOnApproach, \.openShelfOnApproach),
        flag(.nowPlayingPeeks, \.nowPlayingPeeks),
        list(Key.ignoredPlayers.rawValue) { $0.ignoredPlayers } set: { $0.ignoredPlayers = $1 },
        number(.pausedLinger, \.pausedLinger) { NowPlayingRules.pausedLingers.contains($0) },
        flag(.timerSound, \.timerSound),
        text(.focusSoundscape, \.focusSoundscapeName) { FocusSoundscape(rawValue: $0) != nil },
        number(.soundscapeVolume, \.soundscapeVolume) { (0.1...1).contains($0) },
        text(.surfaceStyle, \.surfaceStyle) { SurfaceStyle(rawValue: $0) != nil },
        text(.accentMode, \.accentMode) { AccentMode(rawValue: $0) != nil },
        text(.accentColor, \.accentHex) { ActivityColor(hex: $0) != nil },
        flag(.ambientGlow, \.ambientGlow),
        flag(.progressLine, \.progressLine),
        text(.openSize, \.openSizeName) { OpenSize(rawValue: $0) != nil },
        flag(.showCompanion, \.showCompanion),
        text(.companionSkin, \.companionSkin) { CompanionSkin(rawValue: $0) != nil },
        flag(.companionTracksPointer, \.companionTracksPointer),
    ]

    private static let parts: [Entry] = LiltPart.allCases.map { part in
        Entry(key: part.key, read: { .flag($0[part]) }, write: { preferences, value in
            guard case .flag(let isOn) = value else { return false }
            preferences[part] = isOn
            return true
        })
    }

    private static let arrangement: [Entry] = [
        arrangement(Toolbox.orderKey, \.storedOrder) { $0.with(order: $1) },
        arrangement(Toolbox.hiddenKey, \.storedHidden) { $0.with(hidden: $1) },
        arrangement(Toolbox.toolsKey, \.storedTools) { $0.with(tools: $1) },
    ]

    private static let shortcutEntries: [Entry] = ShortcutAction.allCases.map { action in
        Entry(key: action.key, read: { .text($0.shortcuts[action]?.stored ?? "none") }, write: { preferences, value in
            guard case .text(let stored) = value else { return false }
            let shortcut = IslandShortcut(stored: stored)
            guard shortcut != nil || stored == "none" else { return false }
            preferences.shortcuts[action] = shortcut
            return true
        })
    }

    /// What the setting is until the user changes it.
    static func firstValue(of key: String) -> SettingsBackup.Value {
        switch firstValues[key] {
        case let flag as Bool: .flag(flag)
        case let number as Double: .number(number)
        case let text as String: .text(text)
        default:
            if key == Toolbox.toolsKey { .list(HomeTool.atFirst.map(\.rawValue)) } else {
                ShortcutAction.allCases.contains { $0.key == key } ? .text("none") : .list([])
            }
        }
    }

    /// The settings that are not as Lilt came with them.
    var changedEntries: [Entry] { Self.entries.filter { $0.read(self) != Self.firstValue(of: $0.key) } }

    @discardableResult
    func reset(_ entries: [Entry]) -> SettingsBackup {
        let settings = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, Self.firstValue(of: $0.key)) })
        return restore(SettingsBackup(app: "", settings: settings)).before
    }

    func backup(app: String) -> SettingsBackup {
        SettingsBackup(app: app, settings: Dictionary(uniqueKeysWithValues: Self.entries.map { ($0.key, $0.read(self)) }))
    }

    /// Takes every setting of the backup that this version knows. The others stay as they are. The app hears of all of
    /// it at once, so that nothing starts for a setting the next one turns off again.
    @discardableResult
    func restore(_ backup: SettingsBackup) -> Restored {
        var restored = Restored()
        applyingOnce {
            let entries = Dictionary(uniqueKeysWithValues: Self.entries.map { ($0.key, $0) })
            for (key, value) in backup.settings.sorted(by: { $0.key < $1.key }) {
                guard let entry = entries[key] else { restored.leftOut.append(key); continue }
                let before = entry.read(self)
                guard entry.write(self, value) else { restored.leftOut.append(key); continue }
                restored.count += 1
                if entry.read(self) != before { restored.before.settings[key] = before }
            }
        }
        return restored
    }

    private static func flag(_ key: Key, _ path: ReferenceWritableKeyPath<Preferences, Bool>) -> Entry {
        Entry(key: key.rawValue, read: { .flag($0[keyPath: path]) }, write: { preferences, value in
            guard case .flag(let flag) = value else { return false }
            preferences[keyPath: path] = flag
            return true
        })
    }

    private static func number(_ key: Key, _ path: ReferenceWritableKeyPath<Preferences, Double>, isValid: @escaping (Double) -> Bool) -> Entry {
        Entry(key: key.rawValue, read: { .number($0[keyPath: path]) }, write: { preferences, value in
            guard case .number(let number) = value, isValid(number) else { return false }
            preferences[keyPath: path] = number
            return true
        })
    }

    private static func text(_ key: Key, _ path: ReferenceWritableKeyPath<Preferences, String>, isValid: @escaping (String) -> Bool) -> Entry {
        Entry(key: key.rawValue, read: { .text($0[keyPath: path]) }, write: { preferences, value in
            guard case .text(let text) = value, isValid(text) else { return false }
            preferences[keyPath: path] = text
            return true
        })
    }

    /// An empty list clears the choice. A list of names this version cannot use leaves it alone.
    private static func arrangement(_ key: String, _ stored: KeyPath<Toolbox, [String]>,
                                    change: @escaping (Toolbox, [String]) -> Toolbox) -> Entry {
        Entry(key: key, read: { .list($0.toolbox[keyPath: stored]) }, write: { preferences, value in
            guard case .list(let names) = value else { return false }
            let next = change(preferences.toolbox, names)
            guard names.isEmpty || !next[keyPath: stored].isEmpty else { return false }
            preferences.toolbox = next
            return true
        })
    }

    private static func list(_ key: String, get: @escaping @MainActor (Preferences) -> [String],
                             set: @escaping @MainActor (Preferences, [String]) -> Void) -> Entry {
        Entry(key: key, read: { .list(get($0)) }, write: { preferences, value in
            guard case .list(let list) = value else { return false }
            set(preferences, list)
            return true
        })
    }
}
