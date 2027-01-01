import Foundation

/// One value a key changes.
public struct LevelWrite: Equatable, Sendable {
    public enum Control: Hashable, Sendable {
        /// A Core Audio volume element: 0 is the master, 1 and up are channels.
        case volume(element: UInt32)
        /// 1 for muted, 0 for not.
        case mute
        case brightness
        case keyboardBrightness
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
        guard key.control == .brightness, let level else { return nil }
        let change = LevelChange.press(key, level: level, isMuted: false, steps: steps)
        let writes = change.stretch == nil ? [LevelWrite(.brightness, to: change.level)] : []
        return KeyPlan(writes: writes, levels: [change.level], stretch: change.stretch)
    }

    /// `level` is nil when the keyboard backlight level cannot be read.
    public static func keyboardBrightness(_ key: MediaKey, level: Double?, steps: Int) -> KeyPlan? {
        guard key.control == .keyboardBrightness, let level else { return nil }
        let change = LevelChange.press(key, level: level, isMuted: false, steps: steps)
        let writes = change.stretch == nil ? [LevelWrite(.keyboardBrightness, to: change.level)] : []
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
/// A press that writes some volume channels also tracks the others it read, as passive
/// baselines (their reading, with no write or window), so a change to them counts too.
///
/// Writes are resolved by observation (`observe`):
/// - a value within the tolerance of the latest intended one resolves the property's pending
///   writes, unless it is short of the target on the side the writes came from (a ramp, or an
///   earlier write, can pass through it), or the latest intended value lies within the range of
///   earlier values of the burst (a reversal, or a return to an earlier level): then it counts as
///   still landing. Such writes are confirmed once their trust window ends;
/// - a value inside the span the pending writes cover (from the value before them through every
///   target since, with the tolerance) is a write still landing;
/// - any other value, or a value on a resolved property that is not its intended one, is an
///   external change (a slider, another app) and stops tracking it. The volume channels stop
///   together, since a slider moves them together and planning half from intent and half from
///   readings would break their balance; the mute stops alone.
///
/// A press's reading of a property counts as an observation at the moment of that read (not the
/// press's start), so it can confirm writes, and a sample taken before it is stale. An observation sampled before the latest write of its own
/// property, or before the latest observation or reading already applied to it, is ignored.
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

        /// The intended value lies within the range of earlier values of this burst (or is one of
        /// them), so seeing it proves nothing: an earlier write still landing, or ramping between
        /// two earlier values, can pass through it.
        var isAmbiguous: Bool {
            let earlier = history.dropLast()
            guard let low = earlier.min(), let high = earlier.max() else { return false }
            return intended >= low - PendingIntent.tolerance && intended <= high + PendingIntent.tolerance
        }

        func trustsPending(at now: TimeInterval) -> Bool {
            unresolved && now >= lastWrite && now - lastWrite <= PendingIntent.window
        }

        /// Whether an observed value proves the pending writes landed: within the tolerance of the
        /// target, not ambiguous, and not short of it on the side the writes came from, where it
        /// could be a ramp (or an earlier write) still on its way. A rounding device that stores
        /// short of the target is confirmed by the trust window instead (`basis`).
        func isConfirmed(by value: Double) -> Bool {
            guard isIntended(value), !isAmbiguous else { return false }
            let offset = value - intended
            guard abs(offset) > 1e-9, let earlier = history.dropLast().max() else { return true }
            return earlier < intended ? offset > 0 : offset < 0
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
            guard let index = elements.firstIndex(of: element) else { return }
            see(value, at: index, time: observation.time)
        case .mute(let muted):
            see(muted, time: observation.time)
        }
    }

    /// One value of a channel, seen at `time` by a listener or (`read`) a press's read, which is
    /// never stale. Returns false if it showed an external change (and the channels stopped).
    @discardableResult
    private mutating func see(_ value: Double, at index: Int, time: TimeInterval, read: Bool = false) -> Bool {
        guard var channel = channels[index] else { return true }
        guard read || (time >= channel.lastWrite && time >= channel.lastObserved) else { return true }
        channel.lastObserved = max(channel.lastObserved, time)
        if channel.unresolved {
            if channel.isConfirmed(by: value) {
                channel = channel.resolved
            } else if !channel.inSpan(value) {
                stopChannels()
                return false
            }
        } else if !channel.isIntended(value) {
            // A resolved channel, or one this burst only read, moved: external, for the whole group.
            stopChannels()
            return false
        }
        channels[index] = channel
        return true
    }

    private mutating func see(_ muted: Bool, time: TimeInterval, read: Bool = false) {
        guard var state = mute else { return }
        guard read || (time >= state.lastWrite && time >= state.lastObserved) else { return }
        state.lastObserved = max(state.lastObserved, time)
        if state.unresolved {
            // Both states are in a pending mute's span; only an unambiguous match resolves it.
            if muted == state.intended, !state.isAmbiguous { state = state.resolved }
        } else if muted != state.intended {
            mute = nil
            return
        }
        mute = state
    }

    /// What to plan from, given what was just read on `device`. `readTimes` holds, for each level,
    /// the time taken immediately before that property was read, and `muteReadTime` the mute's:
    /// each reading counts as an observation at its own time (never the transaction's start), and
    /// each property's trust window is judged at it. A level that could not be read is nil, stays
    /// nil, and leaves its channel's state as it was.
    public mutating func basis(device: UInt32, elements: [UInt32], levels read: [Double?], readTimes: [TimeInterval],
                               mute: MuteReading, muteReadTime: TimeInterval) -> (levels: [Double?], mute: MuteReading) {
        guard device == self.device, elements == self.elements, read.count == channels.count,
              readTimes.count == read.count else {
            clear()
            return (read, mute)
        }
        // The read is an observation too, and a newer one than any sample taken before it.
        for index in read.indices {
            guard let level = read[index] else { continue }
            if !see(level, at: index, time: readTimes[index], read: true) { break }
        }
        if case .known(let muted) = mute { see(muted, time: muteReadTime, read: true) }
        // Past its own window, an unresolved write must read as intended (it landed), or the
        // channels stop; within it, the reading lay in its span (else `see` stopped them).
        let expired = read.indices.contains { index in
            guard let level = read[index], let channel = channels[index], channel.unresolved,
                  !channel.trustsPending(at: readTimes[index]) else { return false }
            return !channel.isIntended(level)
        }
        if expired { stopChannels() }
        var levels = read
        for index in channels.indices {
            guard read[index] != nil, var channel = channels[index] else { continue }
            if channel.unresolved, !channel.trustsPending(at: readTimes[index]) { channel = channel.resolved }
            channels[index] = channel
            levels[index] = channel.intended
        }
        // The mute on its own. One that cannot be read stays unread: the press goes to macOS.
        guard case .known(let muted) = mute, var state = self.mute else { return (levels, mute) }
        if state.trustsPending(at: muteReadTime) { return (levels, .known(state.intended)) }
        guard muted == state.intended else {
            self.mute = nil
            return (levels, mute)
        }
        state = state.resolved
        self.mute = state
        return (levels, .known(state.intended))
    }

    /// Lilt submitted `writes` (every setter it called, all accepted) on `device`, planned from
    /// `basis` (one level per element, read at `readTimes`, nil where the read failed) and
    /// `mutedBasis` (nil when the output has none). `setterTimes` holds, for each write, the time taken immediately before its
    /// setter: that property's write cutoff, since an observation of it sampled earlier describes
    /// the device before the write. Properties not written are left as they were.
    public mutating func wrote(device: UInt32, elements: [UInt32], basis: [Double?], readTimes: [TimeInterval],
                               mutedBasis: Bool?, writes: [LevelWrite], setterTimes: [TimeInterval]) {
        guard basis.count == elements.count, readTimes.count == elements.count, setterTimes.count == writes.count
        else { return clear() }
        if device != self.device || elements != self.elements || channels.count != elements.count {
            self = PendingIntent()
            self.device = device
            self.elements = elements
            channels = Array(repeating: nil, count: elements.count)
        }
        for (write, now) in zip(writes, setterTimes) {
            switch write.control {
            case .volume(let element):
                guard let index = elements.firstIndex(of: element), let level = basis[index] else { continue }
                record(write.to, at: index, from: level, now: now)
            case .brightness, .keyboardBrightness:
                guard let level = basis.first ?? nil else { continue }
                record(write.to, at: 0, from: level, now: now)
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
        // A press that writes the volume group tracks every member: one it read but did not write
        // (a channel held at 0 while the other steps) keeps that reading as a passive baseline, with
        // no write or window of its own, observed at the moment that member was read (a sample
        // taken before that read is stale). If it moves, the change is external for the whole group.
        let wroteVolume = writes.contains { if case .volume = $0.control { true } else { false } }
        guard wroteVolume else { return }
        for index in channels.indices where channels[index] == nil {
            guard let level = basis[index] else { continue }
            channels[index] = Channel(level, lastWrite: -.infinity, lastObserved: readTimes[index])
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

/// The pure half of applying a volume, display brightness, or keyboard brightness key: reconcile what
/// was read with what Lilt asked for (`PendingIntent`), plan (`KeyPlan`), and record what was
/// submitted. `LevelKeys` adds the device calls around it; the model tests drive it with a simulated device.
public struct LevelKeyPlanner: Equatable, Sendable {
    /// A planned press, with what `applied` needs to record it.
    public struct Press: Equatable, Sendable {
        public let plan: KeyPlan
        let device: UInt32
        let elements: [UInt32]
        let basis: [Double?]
        let mutedBasis: Bool?
        /// For each element in `elements`, when it was read.
        let readTimes: [TimeInterval]
    }

    public private(set) var intent = PendingIntent()

    public init() {}

    public mutating func observe(_ observation: LevelObservation) {
        intent.observe(observation)
    }

    /// `levels`: one per settable element (the master alone, or each settable channel), nil where
    /// the read failed, each read at the matching `readTimes` entry (taken immediately before
    /// that read); the mute was read at `muteReadTime`. Up and down need every level; mute needs
    /// none. Nil: no plan.
    public mutating func volume(_ key: MediaKey, device: UInt32, elements: [UInt32], levels: [Double?], readTimes: [TimeInterval],
                                mute: MuteReading, muteReadTime: TimeInterval, muteSettable: Bool, steps: Int) -> Press? {
        guard readTimes.count == elements.count, levels.count == elements.count else { return nil }
        guard key == .mute || !levels.contains(nil) else {
            // The press goes to macOS, which moves the level and unmutes by itself.
            intent.clear()
            return nil
        }
        // Always every element, read or not: another list of elements would look like another output
        // and lose what was asked of this one.
        let basis = intent.basis(device: device, elements: elements, levels: levels, readTimes: readTimes,
                                 mute: mute, muteReadTime: muteReadTime)
        let channels = zip(elements, basis.levels).compactMap { element, level in level.map { ChannelReading(element: element, level: $0) } }
        guard let plan = KeyPlan.volume(key, readings: channels, mute: basis.mute, muteSettable: muteSettable, steps: steps)
        else { return nil }
        var mutedBasis: Bool?
        if case .known(let muted) = basis.mute { mutedBasis = muted }
        return Press(plan: plan, device: device, elements: elements, basis: basis.levels, mutedBasis: mutedBasis,
                     readTimes: readTimes)
    }

    /// `level` is nil when the brightness could not be read; it was read at `readTime`.
    public mutating func brightness(_ key: MediaKey, display: UInt32, level: Double?, readTime: TimeInterval, steps: Int) -> Press? {
        guard let level else {
            // As for the volume, the press goes to macOS.
            intent.clear()
            return nil
        }
        let basis = intent.basis(device: display, elements: [0], levels: [level], readTimes: [readTime], mute: .unsupported,
                                 muteReadTime: readTime).levels[0]
        guard let plan = KeyPlan.brightness(key, level: basis, steps: steps), let basis else { return nil }
        return Press(plan: plan, device: display, elements: [0], basis: [basis], mutedBasis: nil, readTimes: [readTime])
    }

    /// `level` is nil when the keyboard backlight could not be read; it was read at `readTime`.
    public mutating func keyboardBrightness(_ key: MediaKey, keyboard: UInt64, level: Double?, readTime: TimeInterval, steps: Int) -> Press? {
        guard let level else {
            intent.clear()
            return nil
        }
        let device = UInt32(truncatingIfNeeded: keyboard)
        let basis = intent.basis(device: device, elements: [0], levels: [level], readTimes: [readTime], mute: .unsupported,
                                 muteReadTime: readTime).levels[0]
        guard let plan = KeyPlan.keyboardBrightness(key, level: basis, steps: steps), let basis else { return nil }
        return Press(plan: plan, device: device, elements: [0], basis: [basis], mutedBasis: nil, readTimes: [readTime])
    }

    /// Every setter of `press` succeeded; `setterTimes` holds, for each of `press.plan.writes`,
    /// the time taken immediately before its setter was called.
    public mutating func applied(_ press: Press, setterTimes: [TimeInterval]) {
        guard !press.plan.writes.isEmpty else { return }
        intent.wrote(device: press.device, elements: press.elements, basis: press.basis, readTimes: press.readTimes,
                     mutedBasis: press.mutedBasis, writes: press.plan.writes, setterTimes: setterTimes)
    }

    /// A setter failed, or the device moved: what Lilt asked for can no longer be trusted.
    public mutating func reset() {
        intent.clear()
    }
}
