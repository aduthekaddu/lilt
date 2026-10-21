import Foundation

/// Which cover the island shows while a new track's artwork is on its way. MediaRemote can
/// report a new track before its cover; the previous cover stays up until the new one has
/// decoded or `wait` has passed, so a track change never flashes the placeholder.
public struct ArtworkHold: Equatable, Sendable {
    public enum Face: Hashable, Sendable {
        case placeholder
        case artwork(String)

        public var isArtwork: Bool { if case .artwork = self { true } else { false } }
        public var artworkID: String? { if case .artwork(let id) = self { id } else { nil } }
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

/// How the cover on screen changes from one face to the next.
///
/// Two channels animate it, each only ever by one kind of animation, so what is on screen can be
/// predicted from the animation actually running:
/// - `angle` turns a card about the vertical axis on the `flip` spring. Faces alternate between
///   its even and odd half-turns. SwiftUI retargets a running spring from where it is, keeping
///   its velocity, and so does the estimate here.
/// - `fade` cross-fades a face in over the card (Reduce Motion, or to or from the placeholder)
///   with ease-in-out, one fade at a time.
///
/// A change never replaces a face that is visible. A flip replaces the face turned away from the
/// viewer. A change that arrives while a fade is running waits (`pending`; a later change replaces
/// an earlier one) and starts when that fade has finished, from the face it finished on. A fade
/// therefore only ever blends the composite it started from with one incoming face, and no layer
/// that is still visible is ever dropped.
public struct CoverTurn: Equatable, Sendable {
    public typealias Face = ArtworkHold.Face

    /// A face drawn over the card at a fixed opacity: the face a fade started from.
    public struct Layer: Equatable, Sendable {
        public var face: Face
        public var opacity: Double
    }

    /// What a change did: turned the card, started a fade, or queued behind the running fade.
    public enum Outcome: Equatable, Sendable {
        case flip, fade, queued
    }

    /// A change waiting for the running fade to finish.
    public struct Pending: Equatable, Sendable {
        public var face: Face
        var prefersFade: Bool
        var spring: SpringSpec
        var fadeDuration: Double
    }

    /// Where the running flip spring was released, and how fast it was turning.
    struct FlipRelease: Equatable, Sendable {
        var angle: Double
        var velocity: Double
        var at: Date
        var spring: SpringSpec
    }

    /// Where the flip is heading, in degrees.
    public private(set) var angle: Double = 0
    public private(set) var even: Face
    public private(set) var odd: Face
    private var release: FlipRelease?

    /// The face the running fade started from, drawn opaque over the card (at most one layer).
    public private(set) var under: [Layer] = []
    /// The face fading in over everything else, if a fade has happened since the last flip.
    public private(set) var incoming: Face?
    /// Where the fade channel is heading, and where it was when the incoming face began to fade in.
    public private(set) var fade: Double = 0
    public private(set) var fadeStart: Double = 0
    /// When the running (or last) fade began, and how long it lasts.
    private var fadeBegan: Date?
    private var fadeDuration: Double = 0
    public private(set) var pending: Pending?

    /// Within this many degrees of its target the card counts as at rest.
    static let restAngle = 0.5

    public init(resting face: Face) {
        even = face
        odd = face
    }

    // MARK: Reading the state

    /// The half-turn whose face is visible at `angle`: up to edge-on the old face shows, past it the new one.
    public static func visibleHalfTurn(at angle: Double) -> Int {
        Int((angle / 180).rounded(.toNearestOrAwayFromZero))
    }

    /// The faces turning away and turning in at `angle`, and how far between them (0 to 1).
    public func faces(at angle: Double) -> (from: Face, to: Face, progress: Double) {
        let rest = (angle / 180).rounded(.down)
        let evenFirst = Int(rest) % 2 == 0
        return (evenFirst ? even : odd, evenFirst ? odd : even, angle / 180 - rest)
    }

    /// The card's angle and angular velocity on screen at `now`.
    public func flipState(at now: Date) -> (angle: Double, velocity: Double) {
        guard let release else { return (angle, 0) }
        let state = release.spring.released(offset: release.angle - angle, velocity: release.velocity,
                                            after: now.timeIntervalSince(release.at))
        return (angle + state.offset, state.velocity)
    }

    /// When the running fade finishes, or nil if no fade has run.
    public var fadeEnd: Date? { fadeBegan?.addingTimeInterval(fadeDuration) }

    /// Whether a fade is still running at `now`.
    public func isFading(at now: Date) -> Bool {
        guard let fadeEnd else { return false }
        return now < fadeEnd
    }

    /// The fade channel's value on screen at `now`.
    public func fadeValue(at now: Date) -> Double {
        guard let fadeBegan, fadeDuration > 0 else { return fade }
        return fadeStart + (fade - fadeStart) * TimingCurve.easeInOut.value(at: now.timeIntervalSince(fadeBegan) / fadeDuration)
    }

    /// The incoming face's opacity when the fade channel is at `value`.
    public func fadeFraction(at value: Double) -> Double {
        guard fade > fadeStart else { return 1 }
        return min(1, max(0, (value - fadeStart) / (fade - fadeStart)))
    }

    /// Each face's share of the pixels on screen when the channels are at `angle` and `fade`.
    /// Faces covered completely are left out.
    public func weights(angle: Double, fade value: Double) -> [Face: Double] {
        let (from, to, t) = faces(at: angle)
        var layers = [Layer(face: t < 0.5 ? from : to, opacity: 1)] + under
        if let incoming { layers.append(Layer(face: incoming, opacity: fadeFraction(at: value))) }
        var result: [Face: Double] = [:]
        var uncovered = 1.0
        for layer in layers.reversed() {
            result[layer.face, default: 0] += layer.opacity * uncovered
            uncovered *= 1 - layer.opacity
        }
        return result.filter { $0.value > 0 }
    }

    public func weights(at now: Date) -> [Face: Double] {
        weights(angle: flipState(at: now).angle, fade: fadeValue(at: now))
    }

    /// When every running animation has finished. A pending change is not counted: it starts its
    /// own animation when the running fade ends.
    public var settleDate: Date {
        var date = fadeEnd ?? .distantPast
        if let release {
            let time = release.spring.settlingTime(offset: release.angle - angle, velocity: release.velocity, within: Self.restAngle)
            date = max(date, release.at.addingTimeInterval(time))
        }
        return date
    }

    /// The faces whose images must stay decoded at `now`: those on screen, the one waiting to
    /// fade in, and while anything is still moving, every face it may show.
    public func needed(at now: Date) -> Set<Face> {
        var faces = Set(weights(at: now).keys)
        if let pending { faces.insert(pending.face) }
        if now < settleDate {
            faces.formUnion([even, odd])
            faces.formUnion(under.map(\.face))
            if let incoming { faces.insert(incoming) }
        }
        return faces
    }

    // MARK: Changing

    /// Moves to `face`. While a fade is running the change waits as `pending` (replacing any
    /// earlier pending change) and `startPending` begins it when the fade ends. Otherwise it fades
    /// when `prefersFade` or when a finished fade lies over a card that is still turning, and
    /// turns the card over in every other case.
    @discardableResult
    public mutating func change(to face: Face, prefersFade: Bool, flip spring: SpringSpec, fadeDuration: Double, at now: Date) -> Outcome {
        let change = Pending(face: face, prefersFade: prefersFade, spring: spring, fadeDuration: fadeDuration)
        if isFading(at: now) {
            pending = change
            return .queued
        }
        pending = nil
        return start(change, at: now)
    }

    /// Starts the pending change once the running fade has finished; nil if there is nothing to
    /// start yet.
    public mutating func startPending(at now: Date) -> Outcome? {
        guard let pending, !isFading(at: now) else { return nil }
        self.pending = nil
        return start(pending, at: now)
    }

    private mutating func start(_ change: Pending, at now: Date) -> Outcome {
        let flipNow = flipState(at: now)
        let cardAtRest = abs(flipNow.angle - angle) < Self.restAngle
        if change.prefersFade || (incoming != nil && !cardAtRest) {
            // No fade is running, so a previous incoming face is fully opaque: it alone is the
            // composite on screen, and the new face fades in over it.
            under = incoming.map { [Layer(face: $0, opacity: 1)] } ?? []
            incoming = change.face
            fadeStart = fade
            fade += 1
            fadeBegan = now
            fadeDuration = change.fadeDuration
            return .fade
        }
        if let incoming {
            // A finished fade covers the card, which is at rest, so the card can take its face unseen.
            if Self.visibleHalfTurn(at: angle) % 2 == 0 { even = incoming } else { odd = incoming }
            self.incoming = nil
            under = []
        }
        // Replace the face turned away; the one facing the viewer stays.
        let shown = Self.visibleHalfTurn(at: flipNow.angle)
        if (shown + 1) % 2 == 0 { even = change.face } else { odd = change.face }
        release = FlipRelease(angle: flipNow.angle, velocity: flipNow.velocity, at: now, spring: change.spring)
        angle = Double(shown + 1) * 180
        return .flip
    }
}

/// Which decoded covers to keep: the newest `kept`, and any that are protected (on screen,
/// wanted next, or held by a cover that is still turning or fading), however old.
public struct ArtworkRetention: Equatable, Sendable {
    public private(set) var order: [String] = []
    public let kept: Int

    /// Enough for the cover on screen, the one replacing it and one more in flight.
    public init(kept: Int = 3) {
        self.kept = kept
    }

    /// Records `id` as the newest image and returns the ids to evict.
    public mutating func stored(_ id: String, protecting: Set<String>) -> [String] {
        order.removeAll { $0 == id }
        order.append(id)
        return trim(protecting: protecting.union([id]))
    }

    /// Returns the ids to evict now that `protecting` has changed.
    public mutating func trim(protecting: Set<String>) -> [String] {
        var evicted: [String] = []
        while order.count > kept, let old = order.first(where: { !protecting.contains($0) }) {
            order.removeAll { $0 == old }
            evicted.append(old)
        }
        return evicted
    }
}
