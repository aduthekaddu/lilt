import Foundation

/// Orders the volume and brightness keys the tap took, so each one does what macOS would have
/// done, by Lilt or by the system, in the order pressed. The tap admits events; a worker takes
/// them in order and applies them or re-posts them to the system.
///
/// A re-posted event is handled by macOS later, so nothing after it may be applied by Lilt
/// first. Once any event falls back to the system, every event after it falls back too, until
/// the queue is empty and the re-posted events have come back through the tap (or
/// `returnWindow` has passed without them). While the queue is busy, even an event Lilt would
/// leave alone waits its turn and is re-posted in place.
public struct MediaKeyQueue: Equatable, Sendable {
    public enum Route: Equatable, Sendable {
        /// A key down or repeat Lilt means to apply.
        case apply(press: Int, steps: Int)
        /// The key up of a press Lilt took: nothing to change.
        case consume(press: Int)
        /// An event for the system, queued only to keep its place.
        case system
    }

    public struct Entry: Equatable, Sendable {
        public let id: Int
        public let press: MediaKeyPress
        public let route: Route
    }

    public enum Step: Equatable, Sendable {
        /// Apply it now, then call `resolve(applied:now:)`.
        case apply(Entry)
        /// Nothing to do (a taken press's key up).
        case drop(Entry)
        /// Give the event to the system.
        case repost(Entry)
    }

    /// How long re-posted events may take to come back through the tap before Lilt stops waiting.
    public static let returnWindow: TimeInterval = 0.5
    /// Events held at most. Beyond this (a driver that never returns) keys go straight to the
    /// system rather than wait without end.
    public static let capacity = 64

    private var claims = MediaKeyClaims()
    private var entries: [Entry] = []
    private var lastID = 0
    private var applying = false
    private var fallingBack = false
    private var awaitingReturn = 0
    private var lastRepost: TimeInterval = -.infinity

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var isFallingBack: Bool { fallingBack }

    // MARK: Tap side

    /// The id under which the event is queued, or nil to let it through now.
    public mutating func admit(_ press: MediaKeyPress, modifiers: MediaKeyModifiers, eligible: Bool,
                               now: TimeInterval) -> Int? {
        settle(now: now)
        let route: Route
        switch claims.decide(press, modifiers: modifiers, eligible: eligible) {
        case .apply(let serial): route = .apply(press: serial, steps: modifiers.steps)
        case .consume(let serial): route = .consume(press: serial)
        case .pass:
            guard !entries.isEmpty || fallingBack else { return nil }
            route = .system
        }
        guard entries.count < Self.capacity else {
            if case .apply(let serial, _) = route { claims.handBack(serial) }
            return nil
        }
        lastID += 1
        entries.append(Entry(id: lastID, press: press, route: route))
        return lastID
    }

    /// A re-posted event came back through the tap: macOS has it now.
    public mutating func returned(now: TimeInterval) {
        awaitingReturn = max(0, awaitingReturn - 1)
        settle(now: now)
    }

    /// Lilt stops answering keys (the tap is going away): whatever is queued goes to the system.
    public mutating func fallBack() {
        fallingBack = true
    }

    /// A new tap cannot see re-posts made before it, and starts with no presses taken.
    public mutating func restart() {
        awaitingReturn = 0
        claims = MediaKeyClaims()
    }

    // MARK: Worker side

    /// The next thing to do, in order. `eligible` is asked again here, just before applying,
    /// since the island may have opened since the key was admitted.
    public mutating func next(eligible: (MediaKey) -> Bool, now: TimeInterval) -> Step? {
        guard !applying, let head = entries.first else { return nil }
        switch head.route {
        case .system:
            return repost(now: now)
        case .consume:
            if fallingBack { return repost(now: now) }
            entries.removeFirst()
            return .drop(head)
        case .apply:
            if fallingBack || !eligible(head.press.key) { return repost(now: now) }
            applying = true
            return .apply(head)
        }
    }

    /// Reports the change `next` asked for. A failure re-posts it, and everything after it.
    public mutating func resolve(applied: Bool, now: TimeInterval) -> Step? {
        guard applying else { return nil }
        applying = false
        if applied {
            entries.removeFirst()
            settle(now: now)
            return nil
        }
        return repost(now: now)
    }

    private mutating func repost(now: TimeInterval) -> Step {
        let head = entries.removeFirst()
        switch head.route {
        case .apply(let serial, _), .consume(let serial): claims.handBack(serial)
        case .system: break
        }
        fallingBack = true
        awaitingReturn += 1
        lastRepost = now
        return .repost(head)
    }

    /// Fallback ends once nothing is queued and macOS has every re-posted event.
    private mutating func settle(now: TimeInterval) {
        if now - lastRepost > Self.returnWindow { awaitingReturn = 0 }
        if fallingBack, entries.isEmpty, awaitingReturn == 0 { fallingBack = false }
    }
}

/// One value a key changes, with the value it had, so a failed press can be undone.
public struct LevelWrite: Equatable, Sendable {
    public enum Control: Hashable, Sendable {
        /// A Core Audio volume element: 0 is the master, 1 and up are channels.
        case volume(element: UInt32)
        /// 1 for muted, 0 for not.
        case mute
        case brightness
    }

    public var control: Control
    public var from: Double
    public var to: Double

    public init(_ control: Control, from: Double, to: Double) {
        self.control = control
        self.from = from
        self.to = to
    }
}

/// A press is applied only if every write it needs succeeds.
public enum AllOrNothing {
    /// Writes in order. On the first failure, puts back what was already written (newest first,
    /// best effort) and returns false.
    public static func perform(_ writes: [LevelWrite], write: (LevelWrite.Control, Double) -> Bool) -> Bool {
        var done: [LevelWrite] = []
        for change in writes {
            guard write(change.control, change.to) else {
                for undo in done.reversed() { _ = write(undo.control, undo.from) }
                return false
            }
            done.append(change)
        }
        return true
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
    public var level: Double
    public var isMuted: Bool
    public var stretch: LevelDirection?

    public init(writes: [LevelWrite], level: Double, isMuted: Bool = false, stretch: LevelDirection? = nil) {
        self.writes = writes
        self.level = level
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
        let shown = readings.map(\.level).max() ?? 0
        if key == .mute {
            // Mute needs no volume control, only a mute that can be read and set.
            guard case .known = mute, muteSettable else { return nil }
            return KeyPlan(writes: [LevelWrite(.mute, from: wasMuted ? 1 : 0, to: wasMuted ? 0 : 1)], level: shown, isMuted: !wasMuted)
        }
        guard key.isVolume, !readings.isEmpty else { return nil }
        let unmutes = wasMuted && muteSettable
        let change = LevelChange.press(key, levels: readings.map(\.level), isMuted: wasMuted, steps: steps)
        var writes = zip(readings, change.levels).compactMap { reading, level in
            abs(level - reading.level) > 1e-6 ? LevelWrite(.volume(element: reading.element), from: reading.level, to: level) : nil
        }
        if unmutes { writes.append(LevelWrite(.mute, from: 1, to: 0)) }
        let stretch = writes.isEmpty ? change.stretch : nil
        guard !writes.isEmpty || stretch != nil else { return nil }
        return KeyPlan(writes: writes, level: change.level, isMuted: wasMuted && !unmutes, stretch: stretch)
    }

    /// `level` is nil when the brightness cannot be read.
    public static func brightness(_ key: MediaKey, level: Double?, steps: Int) -> KeyPlan? {
        guard !key.isVolume, let level else { return nil }
        let change = LevelChange.press(key, level: level, isMuted: false, steps: steps)
        let writes = change.stretch == nil ? [LevelWrite(.brightness, from: level, to: change.level)] : []
        return KeyPlan(writes: writes, level: change.level, stretch: change.stretch)
    }
}
