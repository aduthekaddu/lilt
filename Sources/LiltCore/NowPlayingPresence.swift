import Foundation

/// Decides when the Now Playing activity goes away. Players briefly report no item between
/// tracks, so "empty" only starts a short grace period; a paused player lingers longer.
/// Time comes from the caller, who ends the activity when `tick` says so.
public struct NowPlayingPresence: Equatable, Sendable {
    public var emptyGrace: TimeInterval
    public var pausedLinger: TimeInterval
    public private(set) var isShown = false
    /// When the activity ends unless a player state arrives first. Nil while playing or not shown.
    public private(set) var deadline: Date?

    public init(emptyGrace: TimeInterval = 1.5, pausedLinger: TimeInterval = 20) {
        self.emptyGrace = emptyGrace
        self.pausedLinger = pausedLinger
    }

    /// A state with a track arrived. It always keeps the activity, even if a deadline has
    /// just passed and its tick has not run yet.
    public mutating func received(playing: Bool, at now: Date) {
        isShown = true
        // Never sooner than after nothing at all: players pause for a moment between tracks.
        deadline = playing ? nil : now.addingTimeInterval(max(emptyGrace, pausedLinger))
    }

    /// The player reported no item. Repeats never push an existing deadline later.
    public mutating func receivedEmpty(at now: Date) {
        guard isShown else { return }
        let grace = now.addingTimeInterval(emptyGrace)
        deadline = deadline.map { min($0, grace) } ?? grace
    }

    /// True exactly once, when the deadline has passed: the caller should end the activity.
    public mutating func tick(at now: Date) -> Bool {
        guard isShown, let deadline, now >= deadline else { return false }
        reset()
        return true
    }

    /// The activity ended for another reason (the helper died, the source stopped).
    public mutating func reset() {
        isShown = false
        deadline = nil
    }
}
