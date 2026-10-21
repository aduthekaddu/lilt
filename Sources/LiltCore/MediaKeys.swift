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

/// Keeps each press whole: once Lilt takes a key down it takes that press's repeats and its
/// key up too, and once it lets a key down through it lets the rest of the press through, so
/// the system never sees half a press.
public struct MediaKeyClaims: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// Consume the event and change the level.
        case apply
        /// Consume the event and change nothing (a key up).
        case consume
        /// Leave the event to the system.
        case pass
    }

    private var claimed: Set<MediaKey> = []

    public init() {}

    /// `canTake` matters only for a new press: whether Lilt can change this level and show its HUD now.
    public mutating func decide(_ press: MediaKeyPress, canTake: Bool) -> Decision {
        switch (press.isDown, press.isRepeat) {
        case (true, false):
            if canTake {
                claimed.insert(press.key)
                return .apply
            }
            claimed.remove(press.key)
            return .pass
        case (true, true):
            return claimed.contains(press.key) ? .apply : .pass
        case (false, _):
            return claimed.remove(press.key) != nil ? .consume : .pass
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

    public static func steps(shift: Bool, option: Bool) -> Int {
        shift && option ? fine : coarse
    }

    /// Option alone with a volume or brightness key opens Sound or Displays settings in macOS;
    /// that press stays the system's.
    public static func isSystemShortcut(shift: Bool, option: Bool) -> Bool {
        option && !shift
    }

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
}

/// What a press does to a level and its mute. When it changes nothing because the level is
/// already at the limit it pressed against, the HUD stretches that way instead.
public struct LevelChange: Equatable, Sendable {
    public var level: Double
    public var isMuted: Bool
    public var stretch: LevelDirection?

    public init(level: Double, isMuted: Bool, stretch: LevelDirection? = nil) {
        self.level = level
        self.isMuted = isMuted
        self.stretch = stretch
    }

    /// Mute toggles and keeps the level. Up and down step the level and unmute, so a press
    /// against the limit while muted still makes a change (unmuting) and does not stretch.
    public static func press(_ key: MediaKey, level: Double, isMuted: Bool, steps: Int) -> LevelChange {
        guard let direction = key.direction else { return LevelChange(level: level, isMuted: !isMuted) }
        let next = LevelStep.next(from: level, direction, steps: steps)
        let atLimit = abs(next - level) < 1e-6 && !isMuted
        return LevelChange(level: next, isMuted: false, stretch: atLimit ? direction : nil)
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

/// When an observed brightness change may show the HUD. DisplayServices reports every change,
/// including automatic ones (ambient light, dimming before sleep, the ramp back after unlock),
/// so only a change within a second of user input counts as the user's.
public enum ObservedBrightness {
    public static let inputWindow: TimeInterval = 1

    public static func showsHUD(secondsSinceInput: TimeInterval) -> Bool {
        secondsSinceInput >= 0 && secondsSinceInput <= inputWindow
    }
}

extension MotionSystem {
    /// The HUD bar springs back from a stretch on `micro`, the spring for a button press.
    public var stretchReturn: SpringSpec { spring(.micro) }
}
