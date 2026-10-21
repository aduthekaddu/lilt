import Foundation

/// Which cover the island shows while a new track's artwork is on its way. MediaRemote can
/// report a new track before its cover; the previous cover stays up until the new one has
/// decoded or `wait` has passed, so a track change never flashes the placeholder.
public struct ArtworkHold: Equatable, Sendable {
    public enum Face: Hashable, Sendable {
        case placeholder
        case artwork(String)

        public var isArtwork: Bool { if case .artwork = self { true } else { false } }
    }

    public private(set) var face: Face = .placeholder
    /// The artwork the current track asks for.
    public private(set) var wanted: String?
    /// When a held cover gives way to the placeholder if the wanted one has not arrived.
    public private(set) var deadline: Date?
    public let wait: TimeInterval

    public init(wait: TimeInterval = MotionSystem.artworkWait) {
        self.wait = wait
    }

    /// The current track wants `id` (nil for a track without artwork). `available` says whether
    /// its image has decoded. With `holdPrevious` false (a new player, not a new track) nothing
    /// is held over.
    public mutating func want(_ id: String?, available: Bool, now: Date, holdPrevious: Bool = true) {
        wanted = id
        if let id, available {
            face = .artwork(id)
            deadline = nil
        } else if holdPrevious, case .artwork(let shown) = face, shown != id {
            // Keep the first deadline: repeated updates for the same track must not extend the hold.
            if deadline == nil { deadline = now.addingTimeInterval(wait) }
        } else if case .artwork(let shown) = face, shown == id {
            deadline = nil
        } else {
            face = .placeholder
            deadline = nil
        }
    }

    /// The image for `id` finished decoding.
    public mutating func arrived(_ id: String) {
        guard id == wanted else { return }
        face = .artwork(id)
        deadline = nil
    }

    /// Gives up on the held cover once the deadline has passed.
    public mutating func expire(now: Date) {
        guard let deadline, now >= deadline else { return }
        face = .placeholder
        self.deadline = nil
    }
}

/// A cover's progress through its turns about the vertical axis. Each new face adds half a turn;
/// faces alternate between the even and odd half-turns. A new face always replaces the one that
/// is not on screen, so a turn interrupted by another track never swaps the visible cover.
public struct CoverTurn: Equatable, Sendable {
    /// Where the turn is heading, in degrees.
    public private(set) var angle: Double = 0
    public private(set) var even: ArtworkHold.Face
    public private(set) var odd: ArtworkHold.Face
    /// Cross-fade instead of turning (Reduce Motion, or to or from the placeholder).
    public private(set) var fades = false
    /// Where the last turn started, and when, so the angle on screen can be estimated.
    public private(set) var start: (angle: Double, at: Date)?

    public init(resting face: ArtworkHold.Face) {
        even = face
        odd = face
    }

    /// The half-turn whose face is visible at `angle`: up to edge-on the old face shows, past it the new one.
    public static func visibleHalfTurn(at angle: Double) -> Int {
        Int((angle / 180).rounded(.toNearestOrAwayFromZero))
    }

    /// The angle on screen at `now`, assuming the turn runs on `spring` from rest. A turn that
    /// was itself retargeted is only approximated, but the estimate matters only near edge-on,
    /// where neither face is visible.
    public func onScreenAngle(at now: Date, spring: SpringSpec) -> Double {
        guard let start else { return angle }
        return start.angle + (angle - start.angle) * min(1, spring.value(at: now.timeIntervalSince(start.at)))
    }

    public mutating func turn(to face: ArtworkHold.Face, fading: Bool, from onScreen: Double, at now: Date) {
        let shown = Self.visibleHalfTurn(at: onScreen)
        if (shown + 1) % 2 == 0 { even = face } else { odd = face }
        start = (onScreen, now)
        angle = Double(shown + 1) * 180
        fades = fading
    }

    /// The faces turning away and turning in at `angle`, and how far between them (0 to 1).
    public func faces(at angle: Double) -> (from: ArtworkHold.Face, to: ArtworkHold.Face, progress: Double) {
        let rest = (angle / 180).rounded(.down)
        let evenFirst = Int(rest) % 2 == 0
        return (evenFirst ? even : odd, evenFirst ? odd : even, angle / 180 - rest)
    }

    public static func == (lhs: CoverTurn, rhs: CoverTurn) -> Bool {
        lhs.angle == rhs.angle && lhs.even == rhs.even && lhs.odd == rhs.odd && lhs.fades == rhs.fades
            && lhs.start?.angle == rhs.start?.angle && lhs.start?.at == rhs.start?.at
    }
}
