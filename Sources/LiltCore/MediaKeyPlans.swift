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
/// Each property (each volume channel, the mute, brightness) is tracked on its own: its intended
/// value, its history, its latest write, its window and the latest observation applied to it.
/// A property is tracked from the first setter Lilt submits for it; a transaction advances only
/// the properties it wrote, so a mute-only press leaves the channels' state and window as they were.
///
/// Writes are resolved by observation (`observe`):
/// - a value within the tolerance of the latest intended one resolves the property's pending
///   writes, unless that value was also written earlier in the burst (then it is ambiguous, and
///   counts as still landing);
/// - a value inside the span the pending writes cover (from the value before them through every
///   target since, with the tolerance) is a write still landing;
/// - any other value, or a value on a resolved property that is not its intended one, is an
///   external change (a slider, another app) and stops tracking it. The volume channels stop
///   together, since a slider moves them together and planning half from intent and half from
///   readings would break their balance; the mute stops alone.
///
/// An observation sampled before the latest write of its own property, or before the latest
/// observation already applied to it, is stale and ignored.
///
/// A press plans from the intended (canonical) value while the property's writes are unresolved
/// and the reading lies in their span, and also once resolved while the reading stays within
/// the tolerance of it, so a rounded or nearly finished write never costs the next key its step.
/// Otherwise it plans from the reading, and a reading that contradicts the intent stops tracking
/// that property. Unresolved writes are trusted only for a second after the property's own
/// latest write: after that they must read as their intended value, or tracking stops.
public struct PendingIntent: Equatable, Sendable {
    public static let window: TimeInterval = 1
    /// Devices round what they are given; a value this close counts as the same.
    public static let tolerance = 1.0 / 128

    private struct Channel: Equatable, Sendable {
        var intended: Double
        /// The level before the pending writes, then every target since.
        var history: [Double]
        var unresolved = false
        /// When Lilt last called this property's setter.
        var lastWrite: TimeInterval
        var lastObserved = -Double.infinity

        init(_ level: Double, lastWrite: TimeInterval, lastObserved: Double = -.infinity) {
            intended = level
            history = [level]
            self.lastWrite = lastWrite
            self.lastObserved = lastObserved
        }

        var resolved: Channel { Channel(intended, lastWrite: lastWrite, lastObserved: lastObserved) }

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

        func trustsPending(at now: TimeInterval) -> Bool {
            unresolved && now >= lastWrite && now - lastWrite <= PendingIntent.window
        }
    }

    private struct Mute: Equatable, Sendable {
        var intended: Bool
        var history: [Bool]
        var unresolved = false
        var lastWrite: TimeInterval
        var lastObserved = -Double.infinity

        init(_ muted: Bool, lastWrite: TimeInterval, lastObserved: Double = -.infinity) {
            intended = muted
            history = [muted]
            self.lastWrite = lastWrite
            self.lastObserved = lastObserved
        }

        var resolved: Mute { Mute(intended, lastWrite: lastWrite, lastObserved: lastObserved) }
        var isAmbiguous: Bool { history.dropLast().contains(intended) }

        func trustsPending(at now: TimeInterval) -> Bool {
            unresolved && now >= lastWrite && now - lastWrite <= PendingIntent.window
        }
    }

    private var device: UInt32?
    private var elements: [UInt32] = []
    /// One per element; nil for a channel Lilt is not tracking.
    private var channels: [Channel?] = []
    private var mute: Mute?

    public init() {}

    public var isEmpty: Bool { mute == nil && channels.allSatisfy { $0 == nil } }

    /// Whether any write is still waiting to be seen.
    public var isUnresolved: Bool { channels.contains { $0?.unresolved == true } || mute?.unresolved == true }

    /// Applies one value a listener observed. Values for another device, or sampled before the
    /// latest write of their own property, are ignored.
    public mutating func observe(_ observation: LevelObservation) {
        guard device != nil, observation.device == device else { return }
        switch observation.value {
        case .level(let element, let value):
            guard let index = elements.firstIndex(of: element), var channel = channels[index],
                  observation.time >= channel.lastWrite, observation.time >= channel.lastObserved else { return }
            channel.lastObserved = observation.time
            if channel.unresolved {
                if channel.isIntended(value), !channel.isAmbiguous {
                    channel = channel.resolved
                } else if !channel.inSpan(value) {
                    return stopChannels()
                }
            } else if !channel.isIntended(value) {
                return stopChannels()
            }
            channels[index] = channel
        case .mute(let muted):
            guard var state = mute, observation.time >= state.lastWrite, observation.time >= state.lastObserved else { return }
            state.lastObserved = observation.time
            if state.unresolved {
                // Both states are in a pending mute's span; only an unambiguous match resolves it.
                if muted == state.intended, !state.isAmbiguous { state = state.resolved }
            } else if muted != state.intended {
                mute = nil
                return
            }
            mute = state
        }
    }

    /// What to plan from, given what was just read on `device`.
    public mutating func basis(device: UInt32, elements: [UInt32], levels read: [Double], mute: MuteReading,
                               now: TimeInterval) -> (levels: [Double], mute: MuteReading) {
        guard device == self.device, elements == self.elements, read.count == channels.count else {
            clear()
            return (read, mute)
        }
        // The channels, as a group: any contradiction stops them all.
        let contradicted = zip(read, channels).contains { value, tracked in
            guard let channel = tracked else { return false }
            return channel.trustsPending(at: now) ? !channel.inSpan(value) : !channel.isIntended(value)
        }
        var levels = read
        if contradicted {
            stopChannels()
        } else {
            for index in channels.indices {
                guard var channel = channels[index] else { continue }
                // Past its own window, a value that reads as intended has landed.
                if channel.unresolved, !channel.trustsPending(at: now) { channel = channel.resolved }
                channels[index] = channel
                levels[index] = channel.intended
            }
        }
        // The mute on its own. One that cannot be read stays unread: the press goes to macOS.
        guard case .known(let muted) = mute, var state = self.mute else { return (levels, mute) }
        if state.trustsPending(at: now) { return (levels, .known(state.intended)) }
        guard muted == state.intended else {
            self.mute = nil
            return (levels, mute)
        }
        state = state.resolved
        self.mute = state
        return (levels, .known(state.intended))
    }

    /// Lilt submitted `writes` (every setter it called, all accepted) on `device`, planned from
    /// `basis` (one level per element) and `mutedBasis` (nil when the output has none). `now` is
    /// when the first setter was called: an observation of a written property sampled before it
    /// describes the device before this write. Properties not written are left as they were.
    public mutating func wrote(device: UInt32, elements: [UInt32], basis: [Double], mutedBasis: Bool?,
                               writes: [LevelWrite], now: TimeInterval) {
        guard basis.count == elements.count else { return clear() }
        if device != self.device || elements != self.elements || channels.count != elements.count {
            self = PendingIntent()
            self.device = device
            self.elements = elements
            channels = Array(repeating: nil, count: elements.count)
        }
        for write in writes {
            switch write.control {
            case .volume(let element):
                guard let index = elements.firstIndex(of: element) else { continue }
                record(write.to, at: index, from: basis[index], now: now)
            case .brightness:
                guard !elements.isEmpty else { continue }
                record(write.to, at: 0, from: basis[0], now: now)
            case .mute:
                let target = write.to >= 0.5
                var state = mute.flatMap { $0.unresolved ? $0 : nil }
                    ?? Mute(mutedBasis ?? !target, lastWrite: now, lastObserved: mute?.lastObserved ?? -.infinity)
                if target != state.intended {
                    state.history.append(target)
                    state.intended = target
                }
                state.unresolved = true
                state.lastWrite = now
                mute = state
            }
        }
    }

    private mutating func record(_ target: Double, at index: Int, from basis: Double, now: TimeInterval) {
        var channel = channels[index].flatMap { $0.unresolved ? $0 : nil }
            ?? Channel(basis, lastWrite: now, lastObserved: channels[index]?.lastObserved ?? -.infinity)
        if abs(target - channel.intended) > 1e-9 {
            channel.history.append(target)
            channel.intended = target
        }
        channel.unresolved = true
        channel.lastWrite = now
        channels[index] = channel
    }

    private mutating func stopChannels() {
        channels = Array(repeating: nil, count: channels.count)
    }

    public mutating func clear() {
        self = PendingIntent()
    }
}
