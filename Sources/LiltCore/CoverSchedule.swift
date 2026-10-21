import Foundation

/// What `CoverArt`'s task and lifecycle do, as a pure state machine: when to sleep, when to start a
/// queued change, which faces to keep pinned in the image cache, and that nothing runs once the
/// cover has left the screen. The view performs each step and holds no logic of its own.
public struct CoverSchedule: Equatable, Sendable {
    public typealias Face = ArtworkHold.Face

    public enum Step: Equatable, Sendable {
        /// Not due yet (or woken early): sleep until then and step again.
        case sleep(until: Date)
        /// The fade a change waits for has finished: start it (`CoverTurn.wake(at:)`), then `changed`.
        case startPending
        /// Everything has settled and `pinned` now holds only the faces still shown.
        case released
        /// The task was cancelled or the cover has left the screen: do nothing more.
        case stop
    }

    public private(set) var isOnScreen = false
    /// The faces this cover keeps decoded in the cache. Empty once it has left the screen.
    public private(set) var pinned: Set<Face> = []

    public init() {}

    public mutating func appeared(_ turn: CoverTurn, at now: Date) {
        isOnScreen = true
        pinned = turn.needed(at: now)
    }

    /// The cover left the screen: release every pin, and no later step does anything.
    public mutating func disappeared() {
        isOnScreen = false
        pinned = []
    }

    /// The turn changed (a new cover, or a queued change started). Pins what it may show from now
    /// on, before anything else can arrive and evict it.
    public mutating func changed(_ turn: CoverTurn, at now: Date) {
        guard isOnScreen else { return }
        pinned = turn.needed(at: now)
    }

    /// One pass of the task for `turn`, when it starts and each time its sleep ends.
    public mutating func step(_ turn: CoverTurn, cancelled: Bool, at now: Date) -> Step {
        guard isOnScreen, !cancelled else { return .stop }
        let wake = turn.nextWake
        if now < wake.date { return .sleep(until: wake.date) }
        switch wake.action {
        case .startPending:
            return .startPending
        case .settled:
            pinned = turn.needed(at: now)
            return .released
        }
    }
}

/// The identity of `CoverArt`'s task. It includes the motion settings, so changing the preset or
/// Reduce Motion while a change is queued restarts the task, and the restarted task starts that
/// change with the settings current then. `CoverSchedule.step` depends only on the turn and the
/// time, so a restart sleeps until the same moment and never skips or repeats a step.
public struct CoverTaskKey: Equatable, Sendable {
    public let turn: CoverTurn?
    public let motion: MotionSystem

    public init(turn: CoverTurn?, motion: MotionSystem) {
        self.turn = turn
        self.motion = motion
    }
}
