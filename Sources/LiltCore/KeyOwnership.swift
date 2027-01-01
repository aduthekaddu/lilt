import Foundation

/// What a volume, display brightness, or keyboard brightness key changes. Volume and mute are one
/// control: they belong to the same output device, and a key for one can change the other (a step unmutes).
public enum KeyControl: String, Sendable, CaseIterable {
    case output, brightness, keyboardBrightness
}

extension MediaKey {
    public var control: KeyControl {
        switch self {
        case .soundUp, .soundDown, .mute: .output
        case .brightnessUp, .brightnessDown: .brightness
        case .keyboardBrightnessUp, .keyboardBrightnessDown: .keyboardBrightness
        }
    }
}

/// Who answers a control's next press.
public enum KeyOwner: Equatable, Sendable {
    case lilt
    case macOS(Reason)

    public enum Reason: String, Sendable {
        /// macOS had a key of this control less than a second ago, or a generation just began.
        case quiet
        /// A press failed, came out uncertain or took too long; macOS keeps it until the next generation.
        case latched
        /// Lilt's HUD would not be on screen.
        case hidden
        /// The HUD switch is off, or the hardware cannot do it.
        case unavailable
    }
}

/// Whether each control is Lilt's or macOS's. macOS never says when it has applied a key it was
/// handed, so Lilt takes a control back only after it has been quiet for a second: that is an
/// assumption, not a guarantee. Times are on one monotonic clock (system uptime).
///
/// A generation starts when a tap session starts, when the default output device changes
/// (output only) and when the tap is turned back on after the window server disabled it (every
/// control); each starts as macOS's for a second, and clears a latch.
public struct KeyOwnership: Equatable, Sendable {
    public static let quietPeriod: TimeInterval = 1
    /// A transaction (reads, writes and readback) slower than this latches its control.
    public static let slowTransaction: TimeInterval = 0.25

    private struct State: Equatable, Sendable {
        /// When the current generation began.
        var since: TimeInterval
        /// The latest event of this control passed to macOS.
        var lastPassed = -Double.infinity
        var isLatched = false
    }

    private var states: [KeyControl: State]
    /// The snapshot's output generation this ownership has seen.
    public private(set) var outputGeneration: Int

    public init(now: TimeInterval, outputGeneration: Int = 0) {
        states = Dictionary(uniqueKeysWithValues: KeyControl.allCases.map { ($0, State(since: now)) })
        self.outputGeneration = outputGeneration
    }

    public func owner(_ control: KeyControl, now: TimeInterval, hudVisible: Bool, available: Bool) -> KeyOwner {
        guard available else { return .macOS(.unavailable) }
        guard let state = states[control] else { return .macOS(.unavailable) }
        if state.isLatched { return .macOS(.latched) }
        guard hudVisible else { return .macOS(.hidden) }
        if now - max(state.since, state.lastPassed) < Self.quietPeriod { return .macOS(.quiet) }
        return .lilt
    }

    public func isLatched(_ control: KeyControl) -> Bool { states[control]?.isLatched ?? false }

    /// An event of the control went to macOS: its quiet second starts again.
    public mutating func passed(_ control: KeyControl, at time: TimeInterval) {
        guard var state = states[control] else { return }
        state.lastPassed = max(state.lastPassed, time)
        states[control] = state
    }

    /// macOS keeps the control until its next generation.
    public mutating func latch(_ control: KeyControl) {
        states[control]?.isLatched = true
    }

    public mutating func newGeneration(_ control: KeyControl, at time: TimeInterval) {
        guard var state = states[control] else { return }
        state.since = max(state.since, time)
        state.isLatched = false
        states[control] = state
    }

    public mutating func newGeneration(at time: TimeInterval) {
        for control in KeyControl.allCases { newGeneration(control, at: time) }
    }

    /// Starts a generation of the output if the snapshot reports a device change this has not
    /// seen. Returns whether it did.
    @discardableResult
    public mutating func sync(outputGeneration generation: Int, since time: TimeInterval) -> Bool {
        guard generation != outputGeneration else { return false }
        outputGeneration = generation
        newGeneration(.output, at: time)
        return true
    }

    /// Each control's owner as of `now`, for the debug state.
    public func owners(snapshot: MediaKeySnapshot, now: TimeInterval) -> [KeyControl: KeyOwner] {
        var current = self
        current.sync(outputGeneration: snapshot.outputGeneration, since: snapshot.outputSince)
        return Dictionary(uniqueKeysWithValues: KeyControl.allCases.map {
            ($0, current.owner($0, now: now, hudVisible: snapshot.hudVisible, available: snapshot.allows($0)))
        })
    }
}
