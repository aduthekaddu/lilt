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

    /// The player reported nothing: stop holding the previous cover at once. What follows may be
    /// another player, whose first track must not show this one's cover.
    public mutating func endHold() {
        guard deadline != nil else { return }
        face = .placeholder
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
/// A card turns about the vertical axis on the `flip` spring (`angle`); faces alternate between
/// its even and odd half-turns. SwiftUI retargets a running spring from where it is, keeping its
/// velocity, and so does the estimate here. Over the card, a face can cross-fade in with
/// ease-in-out. Fades alternate between two channels, so a new fade never retargets one still
/// animating: what is on screen can always be predicted from the animations actually running.
///
/// Each change picks its transition when it starts, from what is on screen then: it fades with
/// Reduce Motion, to or from the placeholder (or a blend that includes it), and over a card still
/// turning; otherwise it turns the card. A flip replaces the face turned away from the viewer. A
/// fade freezes the blend on screen and fades the new face in over it.
///
/// A change that arrives during a fade to a real cover waits (`pending`; a later change replaces
/// an earlier one) and starts when that fade has finished. A fade to the placeholder never makes a
/// real cover wait: the cover fades in at once over the partly faded placeholder.
public struct CoverTurn: Equatable, Sendable {
    public typealias Face = ArtworkHold.Face

    /// A face drawn over the card at a fixed opacity: part of the blend a fade started from.
    public struct Layer: Equatable, Sendable {
        public var face: Face
        public var opacity: Double
    }

    /// What a change did: turned the card, started a fade, or queued behind the running fade.
    public enum Outcome: Equatable, Sendable {
        case flip, fade, queued
    }

    /// What the view has to do next, and when (`nextWake`).
    public enum Wake: Equatable, Sendable {
        /// Start the pending change: the fade it waits for has finished.
        case startPending
        /// Everything has settled: release the faces no longer shown.
        case settled
    }

    /// A change waiting for the running fade to finish. Its transition, spring and fade length
    /// are all chosen when it starts, from the motion settings then (`wake`).
    public struct Pending: Equatable, Sendable {
        public var face: Face
    }

    /// The motion settings a change starts with. Stored with the animation it starts, so the
    /// model predicts it with exactly what the view animates (`flipSpring`, `fadeDuration`).
    struct Motion: Equatable, Sendable {
        var reduceMotion: Bool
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

    /// One ease-in-out run of a fade channel, from `from` to `from + 1`.
    struct FadeRun: Equatable, Sendable {
        var from: Double
        var began: Date
        var duration: Double

        var end: Date { began.addingTimeInterval(duration) }

        func value(at now: Date) -> Double {
            from + TimingCurve.easeInOut.value(at: duration > 0 ? now.timeIntervalSince(began) / duration : 1)
        }
    }

    /// Where the flip is heading, in degrees.
    public private(set) var angle: Double = 0
    public private(set) var even: Face
    public private(set) var odd: Face
    private var release: FlipRelease?

    /// The blend on screen when the running fade began, bottom to top, drawn over the card.
    public private(set) var under: [Layer] = []
    /// The face fading in over everything else, if a fade has happened since the last flip.
    public private(set) var incoming: Face?
    /// Where each fade channel is heading; the view animates both.
    public private(set) var fadeTargets: [Double] = [0, 0]
    /// The channel `incoming` fades in on.
    public private(set) var fadeChannel = 0
    private var runs: [FadeRun?] = [nil, nil]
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

    /// The face drawn on the card at `angle`, and its rotation about the vertical axis.
    /// Below edge-on this is the outgoing face, turning from flat toward the edge. At edge-on
    /// and after, it is the incoming face, which meets the edge as the same line of pixels and
    /// then turns in to flat. A stored turn uses this so the view cannot pick a different face.
    public struct CardFace: Equatable, Sendable {
        public var face: Face
        public var degrees: Double
    }

    public func card(at angle: Double) -> CardFace {
        let (from, to, progress) = faces(at: angle)
        let turnedIn = progress >= 0.5
        return CardFace(face: turnedIn ? to : from, degrees: (turnedIn ? progress - 1 : progress) * 180)
    }

    /// The turn to draw. A turn already on screen wins over the live face, so a new cover cannot
    /// paint flat before `change(to:)` has started the turn or the fade.
    public static func resolved(_ stored: CoverTurn?, liveFace: Face) -> CoverTurn {
        stored ?? CoverTurn(resting: liveFace)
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

    /// When the fade of `incoming` finishes, or nil if no fade has run.
    public var fadeEnd: Date? { runs[fadeChannel]?.end }

    /// Whether the fade of `incoming` is still running at `now`.
    public func isFading(at now: Date) -> Bool {
        guard let fadeEnd else { return false }
        return now < fadeEnd
    }

    /// The value on screen at `now` of the channel `incoming` fades in on.
    public func fadeValue(at now: Date) -> Double {
        runs[fadeChannel]?.value(at: now) ?? fadeTargets[fadeChannel]
    }

    /// The incoming face's opacity when its channel is at `value`.
    public func fadeFraction(at value: Double) -> Double {
        guard let run = runs[fadeChannel] else { return 1 }
        return min(1, max(0, value - run.from))
    }

    /// Each face's share of the pixels on screen when the card is at `angle` and the incoming
    /// face's channel at `fade`. Faces covered completely are left out.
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
        var date = runs.compactMap { $0?.end }.max() ?? .distantPast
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

    /// When the view must act next, and what to do then (`wake(at:)`).
    public var nextWake: (date: Date, action: Wake) {
        if pending != nil, let fadeEnd { return (fadeEnd, .startPending) }
        return (settleDate, .settled)
    }

    // MARK: Changing

    /// Moves to `face`, now or, during a fade to a real cover, once that fade has finished.
    @discardableResult
    public mutating func change(to face: Face, reduceMotion: Bool, flip spring: SpringSpec, fadeDuration: Double, at now: Date) -> Outcome {
        // A real cover never waits for the placeholder to finish appearing.
        if isFading(at: now), !(incoming == .placeholder && face.isArtwork) {
            pending = Pending(face: face)
            return .queued
        }
        pending = nil
        return start(face, Motion(reduceMotion: reduceMotion, spring: spring, fadeDuration: fadeDuration), at: now)
    }

    /// Does what `nextWake` scheduled: starts the pending change once the fade it waits for has
    /// finished, with the motion settings current now (a preset changed while it waited applies).
    /// Returns nil if nothing was due.
    public mutating func wake(at now: Date, reduceMotion: Bool, flip spring: SpringSpec, fadeDuration: Double) -> Outcome? {
        guard let pending, !isFading(at: now) else { return nil }
        self.pending = nil
        return start(pending.face, Motion(reduceMotion: reduceMotion, spring: spring, fadeDuration: fadeDuration), at: now)
    }

    /// The spring of the turn running now (or that ran last), as the view must animate it.
    public var flipSpring: SpringSpec? { release?.spring }

    /// The length of the fade of `incoming`, as the view must animate it.
    public var fadeDuration: Double? { runs[fadeChannel]?.duration }

    private mutating func start(_ face: Face, _ change: Motion, at now: Date) -> Outcome {
        let flipNow = flipState(at: now)
        let fadeNow = fadeValue(at: now)
        let onScreen = weights(angle: flipNow.angle, fade: fadeNow)
        let cardAtRest = abs(flipNow.angle - angle) < Self.restAngle
        let fades = change.reduceMotion || !face.isArtwork || onScreen[.placeholder] != nil
            || isFading(at: now) || (incoming != nil && !cardAtRest)
        if fades {
            // Freeze the blend on screen over the card and fade the new face in over it.
            var layers = under
            if let incoming { layers.append(Layer(face: incoming, opacity: fadeFraction(at: fadeNow))) }
            // Layers under an opaque one, and transparent ones, show nothing; dropping them changes no pixel.
            if let opaque = layers.lastIndex(where: { $0.opacity >= 1 }) { layers.removeFirst(opaque) }
            layers.removeAll { $0.opacity <= 0 }
            under = layers
            incoming = face
            // The other channel finished at least one fade length ago, so it is at rest.
            fadeChannel = 1 - fadeChannel
            let from = fadeTargets[fadeChannel]
            fadeTargets[fadeChannel] = from + 1
            runs[fadeChannel] = FadeRun(from: from, began: now, duration: change.fadeDuration)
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
        if (shown + 1) % 2 == 0 { even = face } else { odd = face }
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

    /// Returns the ids of every image that `protecting` does not name.
    public mutating func clear(protecting: Set<String>) -> [String] {
        let evicted = order.filter { !protecting.contains($0) }
        order.removeAll { !protecting.contains($0) }
        return evicted
    }
}
