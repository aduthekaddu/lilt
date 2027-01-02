import Foundation

/// The volume, display brightness, and keyboard brightness keys Lilt can take over. Raw values are
/// the key codes macOS puts in a media key event (`NX_KEYTYPE_*`).
public enum MediaKey: Int, Sendable, CaseIterable {
    case soundUp = 0
    case soundDown = 1
    case brightnessUp = 2
    case brightnessDown = 3
    case mute = 7
    case keyboardBrightnessUp = 21
    case keyboardBrightnessDown = 22

    public var isVolume: Bool { self == .soundUp || self == .soundDown || self == .mute }

    /// Nil for mute, which has no direction.
    public var direction: LevelDirection? {
        switch self {
        case .soundUp, .brightnessUp, .keyboardBrightnessUp: .up
        case .soundDown, .brightnessDown, .keyboardBrightnessDown: .down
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

    /// Nil for anything that is not one of Lilt's keys (other subtypes, keyboard illumination toggle,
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

    /// `NX_KEYTYPE_ILLUMINATION_TOGGLE`: keyboard backlight on/off toggle, passed through to macOS.
    public static let keyboardBacklightToggleKeyCode = 23

    /// True when a system-defined event is a keyboard illumination toggle press or release.
    /// The tap passes it through untouched to macOS and records a keyboard pass so the resulting
    /// hardware notification still surfaces a HUD.
    public static func isKeyboardBacklightToggle(subtype: Int, data1: Int) -> Bool {
        guard subtype == Self.mediaKeySubtype, ((data1 >> 16) & 0xFFFF) == keyboardBacklightToggleKeyCode else {
            return false
        }
        let state = (data1 >> 8) & 0xFF
        return state == 0xA || state == 0xB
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

/// Handles one media key at a time, synchronously, in the order the keys arrive: the tap calls
/// it inside its callback and returns its answer to the window server. Nothing is queued or
/// re-posted, so no later key can overtake one macOS is handling.
///
/// Which side answers a key is decided per control (`KeyOwnership`), not per key: a new press
/// is Lilt's only while its control is Lilt's, and ownership overrides press claims, so the
/// moment a control becomes macOS's (a passed press of it, a latch, a new generation) the rest
/// of any press Lilt took on it goes to macOS too. A press that started with macOS stays with
/// macOS to its key up; the repeats and key up of a press Lilt still owns follow its first decision.
public struct MediaKeyDecider: Equatable, Sendable {
    public private(set) var ownership: KeyOwnership
    /// Keys whose current press Lilt took.
    private var claimed: Set<MediaKey> = []

    public init(now: TimeInterval, outputGeneration: Int = 0) {
        ownership = KeyOwnership(now: now, outputGeneration: outputGeneration)
    }

    /// The window server turned the tap off and Lilt turned it back on: keys went to macOS
    /// unseen meanwhile, so every control starts a new generation.
    public mutating func restartAll(now: TimeInterval) {
        ownership.newGeneration(at: now)
        claimed.removeAll()
    }

    /// `apply` changes the level by one step of `steps` and reports the transaction. It runs only
    /// for a key down or repeat Lilt owns.
    public mutating func handle<Change>(_ press: MediaKeyPress, modifiers: MediaKeyModifiers, snapshot: MediaKeySnapshot,
                                        now: TimeInterval,
                                        apply: (MediaKey, _ steps: Int) -> KeyTransaction<Change>) -> MediaKeyOutcome<Change> {
        let control = press.key.control
        if ownership.sync(outputGeneration: snapshot.outputGeneration, since: snapshot.outputSince) { drop(.output) }
        if press.isDown, !press.isRepeat {
            claimed.remove(press.key)
            let owner = ownership.owner(control, now: now, hudVisible: snapshot.hudVisible,
                                        available: snapshot.allows(press.key))
            guard owner == .lilt, !modifiers.isSystemShortcut else { return pass(control, now: now) }
            claimed.insert(press.key)
            return run(press.key, steps: modifiers.steps, now: now, apply: apply)
        }
        guard claimed.contains(press.key) else { return pass(control, now: now) }
        if press.isDown { return run(press.key, steps: modifiers.steps, now: now, apply: apply) }
        claimed.remove(press.key)
        return .consumed(nil)
    }

    private mutating func run<Change>(_ key: MediaKey, steps: Int, now: TimeInterval,
                                      apply: (MediaKey, Int) -> KeyTransaction<Change>) -> MediaKeyOutcome<Change> {
        let transaction = apply(key, steps)
        let control = key.control
        let outcome: MediaKeyOutcome<Change>
        switch transaction.result {
        case .applied(let change):
            outcome = .consumed(change)
        case .uncertain(let change):
            // A setter was called: passing the key now could apply it twice.
            latch(control)
            outcome = .consumed(change)
        case .unchanged:
            latch(control)
            outcome = pass(control, now: now)
        case .outputChanged:
            // The default output moved before main heard: a new generation, macOS's for a second.
            ownership.newGeneration(control, at: now)
            outcome = pass(control, now: now)
        }
        if transaction.duration > KeyOwnership.slowTransaction { latch(control) }
        return outcome
    }

    private mutating func pass<Change>(_ control: KeyControl, now: TimeInterval) -> MediaKeyOutcome<Change> {
        ownership.passed(control, at: now)
        drop(control)
        return .passed
    }

    private mutating func latch(_ control: KeyControl) {
        ownership.latch(control)
        drop(control)
    }

    private mutating func drop(_ control: KeyControl) {
        claimed = claimed.filter { $0.control != control }
    }
}

/// What one press asked of the hardware, and how long the reads, writes and readback took.
public struct KeyTransaction<Change> {
    public enum Result {
        /// Every write was accepted. Show `Change`.
        case applied(Change)
        /// No setter was called: a read failed, or there was no plan.
        case unchanged
        /// A setter reported an error, which may still have changed the device. Show the level
        /// read back, if any.
        case uncertain(Change?)
        /// The default output is no longer the snapshot's device; nothing was read or written.
        case outputChanged
    }

    public var result: Result
    public var duration: TimeInterval

    public init(_ result: Result, duration: TimeInterval = 0) {
        self.result = result
        self.duration = duration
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

/// What the main thread knows that the tap's thread needs, copied under a lock for each key:
/// whether a HUD would be on screen, the default output's capabilities and the built-in
/// display. Main updates it from the island's model and the sources' listeners.
public struct MediaKeySnapshot: Equatable, Sendable {
    /// The default output as the volume source last read it. Nil while the Volume HUD is off
    /// or there is no output, so volume keys are macOS's.
    public struct Output: Equatable, Sendable {
        public var device: UInt32
        public var name: String?
        /// The settable volume elements: the master (0) alone, or each settable channel.
        public var elements: [UInt32]
        public var hasMute: Bool
        public var muteSettable: Bool

        public init(device: UInt32, name: String? = nil, elements: [UInt32], hasMute: Bool, muteSettable: Bool) {
            self.device = device
            self.name = name
            self.elements = elements
            self.hasMute = hasMute
            self.muteSettable = muteSettable
        }
    }

    /// A HUD sent now would be on screen (`IslandModel.showsHUD`).
    public var hudVisible = false
    public private(set) var output: Output?
    /// The built-in display, while the Brightness HUD is on and its brightness can be read and set.
    public var brightnessDisplay: UInt32?
    /// The localized display name for `brightnessDisplay`, shown when non-default.
    public var brightnessDisplayName: String?
    /// The built-in keyboard backlight identifier, while the Brightness HUD is on and keyboard backlight can be read and set.
    public var keyboardBrightnessID: UInt64?
    /// Bumped whenever the default output device changes, at `outputSince` (the tap's clock).
    public private(set) var outputGeneration = 0
    public private(set) var outputSince: TimeInterval = 0

    public init(hudVisible: Bool = false, output: Output? = nil, brightnessDisplay: UInt32? = nil,
                brightnessDisplayName: String? = nil, keyboardBrightnessID: UInt64? = nil) {
        self.hudVisible = hudVisible
        self.output = output
        self.brightnessDisplay = brightnessDisplay
        self.brightnessDisplayName = brightnessDisplayName
        self.keyboardBrightnessID = keyboardBrightnessID
    }

    /// A different device (or none) starts a new generation of the output; new capabilities
    /// of the same device do not.
    public mutating func setOutput(_ next: Output?, now: TimeInterval) {
        if next?.device != output?.device {
            outputGeneration += 1
            outputSince = now
        }
        output = next
    }

    /// Whether the hardware lets Lilt apply this key.
    public func allows(_ key: MediaKey) -> Bool {
        switch key {
        case .mute: output.map { $0.hasMute && $0.muteSettable } ?? false
        case .soundUp, .soundDown: !(output?.elements.isEmpty ?? true)
        case .brightnessUp, .brightnessDown: brightnessDisplay != nil
        case .keyboardBrightnessUp, .keyboardBrightnessDown: keyboardBrightnessID != nil
        }
    }

    /// Whether any key of the control could be applied.
    public func allows(_ control: KeyControl) -> Bool {
        MediaKey.allCases.contains { $0.control == control && allows($0) }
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
/// back. `serial` tells repeated presses apart, since each one holds the stretch for longer.
public struct HUDStretch: Equatable, Sendable {
    public var direction: LevelDirection
    public var serial: Int

    /// How far the bar reaches past its end, in points.
    public static let distance: Double = 6
    /// The reach out is quick and fixed; the bar springs back on `MotionSystem.stretchReturn`.
    public static let reach: TimeInterval = 0.06
    /// The bar starts back this long after the latest press. It is longer than the 90 ms between
    /// repeats of a held key at macOS's default rate, so holding the key does not shake the bar.
    public static let hold: TimeInterval = 0.12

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
/// With the tap running, `tapAllows(changeAt:lastPassedKey:)` decides instead.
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

    /// While the key tap runs: a change shows a HUD only within a second after the tap passed a
    /// brightness key event to macOS (`lastPassedKey`, on the tap's clock). Keys Lilt applies show
    /// their own HUD; every other change shows none. The residual: an ambient change inside that
    /// second still shows a HUD.
    public static func tapAllows(changeAt time: TimeInterval, lastPassedKey: TimeInterval?) -> Bool {
        guard let lastPassedKey else { return false }
        return isRecent(time - lastPassedKey)
    }
}

extension MotionSystem {
    /// The HUD bar springs back from a stretch on `micro`, the spring for a button press.
    public var stretchReturn: SpringSpec { spring(.micro) }
}
