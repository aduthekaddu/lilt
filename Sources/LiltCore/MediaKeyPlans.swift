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

/// How a press's writes came out once at least one setter was called. There is no undo: a write
/// the device accepted may land later (Core Audio property changes can be asynchronous), so
/// writing the old value back could race it. A press that calls no setter (a read failed, or
/// there was no plan) is unchanged, which `KeyTransaction` reports, not this.
public enum WriteOutcome: Equatable, Sendable {
    /// Every setter reported success.
    case applied
    /// A setter reported an error. It may still have changed the device, so the key is not
    /// handed to macOS, which could apply it a second time.
    case uncertain

    /// Writes in order and stops at the first error. No writes (a stretch at the limit) is applied.
    public static func perform(_ writes: [LevelWrite], write: (LevelWrite.Control, Double) -> Bool) -> WriteOutcome {
        for change in writes where !write(change.control, change.to) { return .uncertain }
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

/// A value a source's listener observed on a device (a volume channel, the mute, the built-in
/// display's brightness), sent to the key tap's session and read there before the next key.
/// `time` is when the value was sampled (taken just before the read), on the tap's clock.
public struct LevelObservation: Equatable, Sendable {
    public enum Value: Equatable, Sendable {
        /// A volume element (0 is the master), or element 0 for brightness.
        case level(element: UInt32, Double)
        case mute(Bool)
    }

    public var control: KeyControl
    public var device: UInt32
    public var value: Value
    public var time: TimeInterval

    public init(_ control: KeyControl, device: UInt32, _ value: Value, time: TimeInterval) {
        self.control = control
        self.device = device
        self.value = value
        self.time = time
    }
}

/// What Lilt asked a control for, so a fast burst of keys plans from what it asked rather than
/// from a reading the device has not caught up with, or has rounded. A device may apply a write
/// some time after accepting it, may store a slightly different value than it was given, and
/// brightness ramps through values on its way.
///
/// Writes are resolved by observation (`observe`), per channel and for the mute:
/// - a value within the tolerance of the latest intended one resolves every pending write,
///   unless that value was also written earlier in the burst (then it is ambiguous, and counts
///   as still landing);
/// - a value inside the span the pending writes cover (from the level before them through every
///   target since, with the tolerance) is a write still landing;
/// - any other value, or a value on a resolved channel or mute that is not its intended one,
///   is an external change (a slider, another app) and clears the intent.
///
/// Observations sampled before the latest write, or before the latest observation already
/// applied to that channel or mute, are stale and ignored.
///
/// A press plans from the intended (canonical) level while a channel's writes are unresolved
/// and the reading lies in their span, and also once resolved while the reading stays within
/// the tolerance of it, so a rounded or nearly finished write never costs the next key its step.
/// Otherwise it plans from the reading, and a reading that contradicts the intent clears it.
/// Likewise the intended mute while a mute write is unresolved. Unresolved writes are trusted
/// only for a second after the last write: after that they must read as their intended value,
/// or the intent clears.
public struct PendingIntent: Equatable, Sendable {
    public static let window: TimeInterval = 1
    /// Devices round what they are given; a value this close counts as the same.
    public static let tolerance = 1.0 / 128

    private struct Channel: Equatable, Sendable {
        var intended: Double
        /// The level before the pending writes, then every target since.
        var history: [Double]
        var unresolved = false
        var lastObserved = -Double.infinity

        init(_ level: Double, lastObserved: Double = -.infinity) {
            intended = level
            history = [level]
            self.lastObserved = lastObserved
        }

        var resolved: Channel { Channel(intended, lastObserved: lastObserved) }

        var low: Double { history.min() ?? intended }
        var high: Double { history.max() ?? intended }

        func inSpan(_ value: Double) -> Bool {
            value >= low - PendingIntent.tolerance && value <= high + PendingIntent.tolerance
        }

        func isIntended(_ value: Double) -> Bool { abs(value - intended) <= PendingIntent.tolerance }

        /// The intended value was also an earlier value of this burst, so seeing it proves nothing.
        var isAmbiguous: Bool {
            history.dropLast().contains { abs($0 - intended) <= PendingIntent.tolerance }
        }
    }

    private struct Mute: Equatable, Sendable {
        var intended: Bool
        var history: [Bool]
        var unresolved = false
        var lastObserved = -Double.infinity

        init(_ muted: Bool, lastObserved: Double = -.infinity) {
            intended = muted
            history = [muted]
            self.lastObserved = lastObserved
        }

        var resolved: Mute { Mute(intended, lastObserved: lastObserved) }
        var isAmbiguous: Bool { history.dropLast().contains(intended) }
    }

    private var device: UInt32?
    private var elements: [UInt32] = []
    private var channels: [Channel] = []
    private var mute: Mute?
    private var lastWrite: TimeInterval?

    public init() {}

    public var isEmpty: Bool { lastWrite == nil }

    /// Whether any write is still waiting to be seen.
    public var isUnresolved: Bool { channels.contains(where: \.unresolved) || mute?.unresolved == true }

    /// Applies one value a listener observed. Values for another device, or sampled too early, are ignored.
    public mutating func observe(_ observation: LevelObservation) {
        guard let lastWrite, observation.device == device, observation.time >= lastWrite else { return }
        switch observation.value {
        case .level(let element, let value):
            guard let index = elements.firstIndex(of: element), observation.time >= channels[index].lastObserved else { return }
            var channel = channels[index]
            channel.lastObserved = observation.time
            if channel.unresolved {
                if channel.isIntended(value), !channel.isAmbiguous {
                    channel = channel.resolved
                } else if !channel.inSpan(value) {
                    return clear()
                }
            } else if !channel.isIntended(value) {
                return clear()
            }
            channels[index] = channel
        case .mute(let muted):
            guard var state = mute, observation.time >= state.lastObserved else { return }
            state.lastObserved = observation.time
            if state.unresolved {
                // Both states are in a pending mute's span; only an unambiguous match resolves it.
                if muted == state.intended, !state.isAmbiguous { state = state.resolved }
            } else if muted != state.intended {
                return clear()
            }
            mute = state
        }
    }

    /// What to plan from, given what was just read on `device`.
    public mutating func basis(device: UInt32, elements: [UInt32], levels read: [Double], mute: MuteReading,
                               now: TimeInterval) -> (levels: [Double], mute: MuteReading) {
        guard let lastWrite, now >= lastWrite, device == self.device,
              elements == self.elements, read.count == channels.count else {
            clear()
            return (read, mute)
        }
        // Past the window, unresolved writes are no longer trusted to be landing.
        let trustsPending = now - lastWrite <= Self.window
        let contradicted = zip(read, channels).contains { value, channel in
            channel.unresolved && trustsPending ? !channel.inSpan(value) : !channel.isIntended(value)
        }
        var muteContradicted = false
        if case .known(let muted) = mute, let state = self.mute, !(state.unresolved && trustsPending), muted != state.intended {
            muteContradicted = true
        }
        if contradicted || muteContradicted {
            clear()
            return (read, mute)
        }
        if !trustsPending {
            // Every value reads as intended: whatever was pending has landed.
            channels = channels.map(\.resolved)
            self.mute = self.mute?.resolved
        }
        let levels = channels.map(\.intended)
        // A mute that cannot be read stays unread: the press goes to macOS rather than guess.
        if case .known = mute, let state = self.mute { return (levels, .known(state.intended)) }
        return (levels, mute)
    }

    /// Lilt's writes moved the control from `basis` to `targets`, and the mute from `mutedFrom`
    /// to `mutedTo` (both nil when the output has none). `now` is when the first setter was
    /// called: observations sampled before it describe the device before these writes.
    public mutating func wrote(device: UInt32, elements: [UInt32], from basis: [Double], to targets: [Double],
                               mutedFrom: Bool?, mutedTo: Bool?, now: TimeInterval) {
        guard basis.count == targets.count, elements.count == targets.count else { return clear() }
        if lastWrite == nil || device != self.device || elements != self.elements || channels.count != targets.count {
            self = PendingIntent()
            self.device = device
            self.elements = elements
            channels = basis.map { Channel($0) }
        }
        for index in targets.indices {
            var channel = channels[index]
            if !channel.unresolved { channel = Channel(basis[index], lastObserved: channel.lastObserved) }
            if abs(targets[index] - channel.intended) > 1e-9 {
                channel.history.append(targets[index])
                channel.intended = targets[index]
                channel.unresolved = true
            }
            channels[index] = channel
        }
        if let mutedTo {
            var state = mute.flatMap { $0.unresolved ? $0 : nil }
                ?? Mute(mutedFrom ?? mutedTo, lastObserved: mute?.lastObserved ?? -.infinity)
            if mutedTo != state.intended {
                state.history.append(mutedTo)
                state.intended = mutedTo
                state.unresolved = true
            }
            mute = state
        } else {
            mute = nil
        }
        lastWrite = now
    }

    public mutating func clear() {
        self = PendingIntent()
    }
}
