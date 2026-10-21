import Foundation

/// One value a key changes.
public struct LevelWrite: Equatable, Sendable {
    public enum Control: Hashable, Sendable {
        /// A Core Audio volume element: 0 is the master, 1 and up are channels.
        case volume(element: UInt32)
        /// 1 for muted, 0 for not.
        case mute
        case brightness
    }

    public var control: Control
    public var to: Double

    public init(_ control: Control, to: Double) {
        self.control = control
        self.to = to
    }
}

/// How a press's writes came out. There is no undo: a write the device accepted may land later
/// (Core Audio property changes can be asynchronous), so writing the old value back could race it.
public enum WriteOutcome: Equatable, Sendable {
    /// Every write was accepted.
    case applied
    /// Nothing was submitted: the first write was refused.
    case unchanged
    /// A write was refused after an earlier one was accepted.
    case uncertain

    /// Writes in order and stops at the first refusal. No writes (a stretch at the limit) is applied.
    public static func perform(_ writes: [LevelWrite], write: (LevelWrite.Control, Double) -> Bool) -> WriteOutcome {
        for (index, change) in writes.enumerated() where !write(change.control, change.to) {
            return index == 0 ? .unchanged : .uncertain
        }
        return .applied
    }
}

/// A volume channel as read before a press.
public struct ChannelReading: Equatable, Sendable {
    public var element: UInt32
    public var level: Double

    public init(element: UInt32, level: Double) {
        self.element = element
        self.level = level
    }
}

/// An output's mute as read before a press.
public enum MuteReading: Equatable, Sendable {
    /// The output has no mute control.
    case unsupported
    /// It has one, but reading it failed.
    case unreadable
    case known(Bool)
}

/// What a key press writes and what the HUD then shows. Nil when Lilt cannot apply it, so the
/// key goes to the system.
public struct KeyPlan: Equatable, Sendable {
    public var writes: [LevelWrite]
    /// Every channel's level after the press, in the order of the readings planned from.
    public var levels: [Double]
    public var isMuted: Bool
    public var stretch: LevelDirection?

    /// What the HUD shows: the loudest channel.
    public var level: Double { levels.max() ?? 0 }

    public init(writes: [LevelWrite], levels: [Double], isMuted: Bool = false, stretch: LevelDirection? = nil) {
        self.writes = writes
        self.levels = levels
        self.isMuted = isMuted
        self.stretch = stretch
    }

    /// `readings`: the master alone, or every settable channel (all of them, or none if any
    /// could not be read). A mute that exists but cannot be read is never guessed at: the press
    /// goes to the system, since an output that is in fact muted must unmute (or toggle) as macOS would.
    public static func volume(_ key: MediaKey, readings: [ChannelReading], mute: MuteReading, muteSettable: Bool,
                              steps: Int) -> KeyPlan? {
        let wasMuted: Bool
        switch mute {
        case .unreadable: return nil
        case .unsupported: wasMuted = false
        case .known(let muted): wasMuted = muted
        }
        let current = readings.map(\.level)
        if key == .mute {
            // Mute needs no volume control, only a mute that can be read and set.
            guard case .known = mute, muteSettable else { return nil }
            return KeyPlan(writes: [LevelWrite(.mute, to: wasMuted ? 0 : 1)], levels: current, isMuted: !wasMuted)
        }
        guard key.isVolume, !readings.isEmpty else { return nil }
        let unmutes = wasMuted && muteSettable
        let change = LevelChange.press(key, levels: current, isMuted: wasMuted, steps: steps)
        var writes = zip(readings, change.levels).compactMap { reading, level in
            abs(level - reading.level) > 1e-6 ? LevelWrite(.volume(element: reading.element), to: level) : nil
        }
        // Unmute first, as the key's first effect; a refused level after it is uncertain.
        if unmutes { writes.insert(LevelWrite(.mute, to: 0), at: 0) }
        let stretch = writes.isEmpty ? change.stretch : nil
        guard !writes.isEmpty || stretch != nil else { return nil }
        return KeyPlan(writes: writes, levels: change.levels, isMuted: wasMuted && !unmutes, stretch: stretch)
    }

    /// `level` is nil when the brightness cannot be read.
    public static func brightness(_ key: MediaKey, level: Double?, steps: Int) -> KeyPlan? {
        guard !key.isVolume, let level else { return nil }
        let change = LevelChange.press(key, level: level, isMuted: false, steps: steps)
        let writes = change.stretch == nil ? [LevelWrite(.brightness, to: change.level)] : []
        return KeyPlan(writes: writes, levels: [change.level], stretch: change.stretch)
    }
}

/// What Lilt last asked a control for, so a fast burst of keys plans from what it asked rather
/// than from a reading the device has not caught up with. A device may report a write some
/// time after accepting it, and brightness ramps through values on its way.
///
/// Within a second of the last write, a reading inside the span the outstanding writes cover
/// (from the level before the first write in the window through every target since, with a
/// small tolerance) is an older observation: plan from the intended level, and the intended
/// mute. A reading outside the span is an external change (a slider, another app): plan from
/// the reading, and the intent restarts there. After a second without writes the intent expires.
public struct PendingIntent: Equatable, Sendable {
    public static let window: TimeInterval = 1
    /// Devices round what they are given; a reading this close to the span counts as inside it.
    public static let tolerance = 1.0 / 128

    private var levels: [Double] = []
    private var muted: Bool?
    private var low: [Double] = []
    private var high: [Double] = []
    private var lastWrite: TimeInterval?

    public init() {}

    public var isEmpty: Bool { lastWrite == nil }

    /// What to plan from, given what was just read.
    public mutating func basis(levels read: [Double], mute: MuteReading, now: TimeInterval) -> (levels: [Double], mute: MuteReading) {
        guard let lastWrite, now >= lastWrite, now - lastWrite <= Self.window, read.count == levels.count,
              zip(read, zip(low, high)).allSatisfy({ value, span in
                  value >= span.0 - Self.tolerance && value <= span.1 + Self.tolerance
              }) else {
            clear()
            return (read, mute)
        }
        // A mute that cannot be read stays unread: the press goes to macOS rather than guess.
        if case .known = mute, let muted { return (levels, .known(muted)) }
        return (levels, mute)
    }

    /// Lilt's writes moved the control from `basis` to `targets` (and the mute to `muted`, nil
    /// when the output has none).
    public mutating func wrote(from basis: [Double], to targets: [Double], muted: Bool?, now: TimeInterval) {
        if lastWrite == nil || low.count != targets.count || basis.count != targets.count {
            low = basis.count == targets.count ? basis : targets
            high = low
        }
        low = zip(low, targets).map { min($0, $1) }
        high = zip(high, targets).map { max($0, $1) }
        levels = targets
        self.muted = muted
        lastWrite = now
    }

    public mutating func clear() {
        self = PendingIntent()
    }
}
