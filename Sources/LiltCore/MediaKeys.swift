import Foundation

/// The volume and brightness keys Lilt can take over. Raw values are the key codes macOS
/// puts in a media key event (`NX_KEYTYPE_*`).
public enum MediaKey: Int, Sendable, CaseIterable {
    case soundUp = 0
    case soundDown = 1
    case brightnessUp = 2
    case brightnessDown = 3
    case mute = 7

    public var isVolume: Bool { self == .soundUp || self == .soundDown || self == .mute }

    /// Nil for mute, which has no direction.
    public var direction: LevelDirection? {
        switch self {
        case .soundUp, .brightnessUp: .up
        case .soundDown, .brightnessDown: .down
        case .mute: nil
        }
    }
}

/// One media key event, decoded from a system-defined event's subtype and `data1`.
public struct MediaKeyPress: Equatable, Sendable {
    public var key: MediaKey
    /// False for a key up. A held key repeats as further key downs with `isRepeat` set.
    public var isDown: Bool
    public var isRepeat: Bool

    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS`: the subtype media keys arrive with.
    public static let mediaKeySubtype = 8

    public init(key: MediaKey, isDown: Bool, isRepeat: Bool = false) {
        self.key = key
        self.isDown = isDown
        self.isRepeat = isRepeat
    }

    /// Nil for anything that is not one of Lilt's keys (other subtypes, keyboard illumination,
    /// play and pause), which must pass through untouched. `data1` holds the key code in bits
    /// 16–31, the key state in bits 8–15 (0xA down, 0xB up) and the repeat flag in bit 0.
    public init?(subtype: Int, data1: Int) {
        guard subtype == Self.mediaKeySubtype, let key = MediaKey(rawValue: (data1 >> 16) & 0xFFFF) else { return nil }
        switch (data1 >> 8) & 0xFF {
        case 0xA: isDown = true
        case 0xB: isDown = false
        default: return nil
        }
        self.key = key
        isRepeat = data1 & 0x1 != 0
    }
}

/// Modifier keys held with a media key.
public struct MediaKeyModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = MediaKeyModifiers(rawValue: 1 << 0)
    public static let option = MediaKeyModifiers(rawValue: 1 << 1)
    public static let control = MediaKeyModifiers(rawValue: 1 << 2)
    public static let command = MediaKeyModifiers(rawValue: 1 << 3)

    /// Presses macOS gives another meaning, which stay the system's: Option alone opens Sound or
    /// Displays settings, Control with the brightness keys adjusts an external display, and
    /// Command with brightness down toggles mirroring. Any Control or Command press passes.
    public var isSystemShortcut: Bool {
        contains(.control) || contains(.command) || (contains(.option) && !contains(.shift))
    }

    /// Sixteenths, or sixty-fourths with Shift and Option held.
    public var steps: Int {
        contains(.shift) && contains(.option) ? LevelStep.fine : LevelStep.coarse
    }
}

/// Keeps each press whole, so a key always does what macOS would have done, by Lilt or by the
/// system. Lilt takes a new press only when it can apply the key and show its HUD; it keeps a
/// taken press (its repeats and key up) only while that stays true, and gives the rest of the
/// press to the system as soon as it does not. A press is numbered when taken, so a change that
/// fails can hand the rest of it back.
public struct MediaKeyClaims: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// Consume the event and change the level.
        case apply(press: Int)
        /// Consume the event and change nothing (a key up).
        case consume(press: Int)
        /// Leave the event to the system.
        case pass
    }

    private var claimed: [MediaKey: Int] = [:]
    private var lastPress = 0

    public init() {}

    /// `eligible`: whether Lilt can apply this key and show its HUD now, asked of every event.
    public mutating func decide(_ press: MediaKeyPress, modifiers: MediaKeyModifiers, eligible: Bool) -> Decision {
        if press.isDown, !press.isRepeat {
            claimed[press.key] = nil
            guard eligible, !modifiers.isSystemShortcut else { return .pass }
            lastPress += 1
            claimed[press.key] = lastPress
            return .apply(press: lastPress)
        }
        guard let serial = claimed[press.key] else { return .pass }
        guard eligible else {
            // The HUD can no longer show: the rest of this press is the system's.
            claimed[press.key] = nil
            return .pass
        }
        if press.isDown { return .apply(press: serial) }
        claimed[press.key] = nil
        return .consume(press: serial)
    }

    /// The press went to the system after all: its later events pass.
    mutating func handBack(_ press: Int) {
        if let key = claimed.first(where: { $0.value == press })?.key { claimed[key] = nil }
    }
}

/// Handles one media key at a time, synchronously, in the order the keys arrive: the tap calls
/// it inside its callback and returns its answer to the window server. A key Lilt takes is
/// applied right there; only if every write succeeds is the event consumed. Otherwise the
/// original event goes back unchanged, so macOS handles that very key in its place in the
/// stream, and the rest of the press goes to macOS too. Nothing is queued or re-posted, so no
/// later key can overtake one macOS is handling.
public struct MediaKeyDecider: Equatable, Sendable {
    private var claims = MediaKeyClaims()

    public init() {}

    /// `eligible`: whether Lilt can apply this key and show its HUD at this moment. `apply`
    /// changes the level by one step of `steps` and returns what to show, or nil if any read or
    /// write failed (after undoing what it could).
    public mutating func handle<Change>(_ press: MediaKeyPress, modifiers: MediaKeyModifiers, eligible: Bool,
                                        apply: (MediaKey, _ steps: Int) -> Change?) -> MediaKeyOutcome<Change> {
        switch claims.decide(press, modifiers: modifiers, eligible: eligible) {
        case .pass:
            return .passed
        case .consume:
            return .consumed(nil)
        case .apply(let serial):
            guard let change = apply(press.key, modifiers.steps) else {
                claims.handBack(serial)
                return .passed
            }
            return .consumed(change)
        }
    }
}

public enum MediaKeyOutcome<Change> {
    /// Lilt handled the event: drop it, and show `change` if there is one (a key up has none).
    case consumed(Change?)
    /// Return the event to the window server unchanged.
    case passed

    public var isConsumed: Bool {
        if case .consumed = self { return true }
        return false
    }
}

extension MediaKeyOutcome: Equatable where Change: Equatable {}
extension MediaKeyOutcome: Sendable where Change: Sendable {}

/// What Lilt can take, as the main thread last knew it, so the tap's thread can decide without
/// asking the island. Updated on the main thread when the island or the hardware changes.
public struct MediaKeyEligibility: Equatable, Sendable {
    /// A HUD sent now would be on screen (`IslandModel.showsHUD`).
    public var hudVisible = false
    /// The default output has a settable master volume or settable channels.
    public var volume = false
    public var mute = false
    /// A built-in display whose brightness DisplayServices can read and set.
    public var brightness = false

    public init(hudVisible: Bool = false, volume: Bool = false, mute: Bool = false, brightness: Bool = false) {
        self.hudVisible = hudVisible
        self.volume = volume
        self.mute = mute
        self.brightness = brightness
    }

    public func allows(_ key: MediaKey) -> Bool {
        guard hudVisible else { return false }
        switch key {
        case .mute: return mute
        case .soundUp, .soundDown: return volume
        case .brightnessUp, .brightnessDown: return brightness
        }
    }
}

public enum LevelDirection: String, Sendable {
    case up, down
}

/// How a volume or brightness key moves the level: in sixteenths, or sixty-fourths with Shift
/// and Option held, always landing on a step boundary.
public enum LevelStep {
    public static let coarse = 16
    public static let fine = 64

    /// The next boundary in `direction`. From an off-step value (set by a slider or another app)
    /// the first press goes to the nearest boundary that way, as macOS does: 0.30 goes up to
    /// 5/16 and down to 4/16. Values within a hair of a boundary count as on it.
    public static func next(from level: Double, _ direction: LevelDirection, steps: Int) -> Double {
        let count = Double(max(1, steps))
        var position = min(1, max(0, level)) * count
        if abs(position - position.rounded()) < 1e-4 { position = position.rounded() }
        let target = direction == .up ? position.rounded(.down) + 1 : position.rounded(.up) - 1
        return min(count, max(0, target)) / count
    }

    /// Steps channels that have no master control together, keeping their balance: the loudest
    /// moves to its next boundary and every other channel moves by the same amount from its own
    /// value, clamped to 0 to 1. A single level steps as `next(from:_:steps:)`.
    public static func next(channels: [Double], _ direction: LevelDirection, steps: Int) -> [Double] {
        let levels = channels.map { min(1, max(0, $0)) }
        guard let loudest = levels.max() else { return [] }
        let delta = next(from: loudest, direction, steps: steps) - loudest
        return levels.map { min(1, max(0, $0 + delta)) }
    }
}

/// What a press does to a level and its mute. When it changes nothing because the level is
/// already at the limit it pressed against, the HUD stretches that way instead.
public struct LevelChange: Equatable, Sendable {
    /// One value per control: the master alone, or each channel.
    public var levels: [Double]
    public var isMuted: Bool
    public var stretch: LevelDirection?

    /// What the HUD shows: the loudest channel.
    public var level: Double { levels.max() ?? 0 }

    public init(levels: [Double], isMuted: Bool, stretch: LevelDirection? = nil) {
        self.levels = levels
        self.isMuted = isMuted
        self.stretch = stretch
    }

    public init(level: Double, isMuted: Bool, stretch: LevelDirection? = nil) {
        self.init(levels: [level], isMuted: isMuted, stretch: stretch)
    }

    /// Mute toggles and keeps the levels. Up and down step the levels and unmute, so a press
    /// against the limit while muted still makes a change (unmuting) and does not stretch.
    public static func press(_ key: MediaKey, levels: [Double], isMuted: Bool, steps: Int) -> LevelChange {
        guard let direction = key.direction else { return LevelChange(levels: levels, isMuted: !isMuted) }
        let next = LevelStep.next(channels: levels, direction, steps: steps)
        let unchanged = zip(next, levels).allSatisfy { abs($0 - $1) < 1e-6 }
        return LevelChange(levels: next, isMuted: false, stretch: unchanged && !isMuted ? direction : nil)
    }

    public static func press(_ key: MediaKey, level: Double, isMuted: Bool, steps: Int) -> LevelChange {
        press(key, levels: [level], isMuted: isMuted, steps: steps)
    }
}

/// A press the HUD acknowledges by stretching its bar toward the pressed limit and springing
/// back. `serial` tells repeated presses apart, since each one restarts the stretch.
public struct HUDStretch: Equatable, Sendable {
    public var direction: LevelDirection
    public var serial: Int

    /// How far the bar reaches past its end, in points.
    public static let distance: Double = 6
    /// The reach out is quick and fixed; the bar springs back on `MotionSystem.stretchReturn`.
    public static let reach: TimeInterval = 0.06

    public init(direction: LevelDirection, serial: Int) {
        self.direction = direction
        self.serial = serial
    }

    /// Signed offset of the bar's pressed end: positive stretches right (up), negative left (down).
    public var offset: Double { direction == .up ? Self.distance : -Self.distance }
}

/// When an observed brightness change may show the HUD, while Lilt does not run the key tap
/// (replacement off, or no Accessibility). DisplayServices reports every change, including
/// automatic ones (ambient light, dimming before sleep, the ramp back after unlock), so only a
/// change within a second of a media key counts as the user's. Both ages are sampled when
/// DisplayServices reports the change, not when the main thread gets to it, so a delay on the
/// way cannot cost a real press its HUD.
///
/// Brightness keys arrive as system-defined events (type 14), so the age of the last one is the
/// precise signal: typing or moving the mouse does not refresh it. Whether the window server
/// tracks that type for `CGEventSourceSecondsSinceLastEventType` is not documented, and an
/// untracked type reads as a huge age even right after a key. So the rule trusts the media key
/// age only once it has seen it fresh (which a real key press proves); until then it falls
/// back to the age of any input, which a real key also refreshes. Either way a real brightness
/// key always shows the HUD; once tracking is proven, unrelated input no longer does.
///
/// This is a heuristic: without the tap Lilt cannot see which key was pressed, so an automatic
/// change within a second of another media key (volume, play) still shows a brightness HUD.
/// With the tap running, brightness keys are applied by Lilt and this rule is not used for them.
public struct ObservedBrightness: Equatable, Sendable {
    public static let inputWindow: TimeInterval = 1

    /// The media key age has been seen within the window at least once.
    public private(set) var mediaKeysTracked = false

    public init() {}

    public mutating func showsHUD(mediaKeyAge: TimeInterval, inputAge: TimeInterval) -> Bool {
        if Self.isRecent(mediaKeyAge) {
            mediaKeysTracked = true
            return true
        }
        return mediaKeysTracked ? false : Self.isRecent(inputAge)
    }

    static func isRecent(_ age: TimeInterval) -> Bool {
        age >= 0 && age <= inputWindow
    }
}

extension MotionSystem {
    /// The HUD bar springs back from a stretch on `micro`, the spring for a button press.
    public var stretchReturn: SpringSpec { spring(.micro) }
}
