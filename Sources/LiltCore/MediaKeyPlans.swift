import Foundation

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
    /// best effort) and returns false; the key then goes to macOS whether or not the undo worked.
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
