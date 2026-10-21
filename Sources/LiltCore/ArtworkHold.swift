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
///   with ease-in-out. SwiftUI adds an interrupting timing curve to the one still running, so the
///   value on screen is the sum of their runs.
///
/// A change never replaces a face that is visible. A flip replaces the face turned away from the
/// viewer. A fade freezes the blend on screen (`under`) and fades the new face in over it, and a
/// change during a fade fades too.
public struct CoverTurn: Equatable, Sendable {
    public typealias Face = ArtworkHold.Face

    /// A face drawn over the card at a fixed opacity: part of the blend a fade started from.
    public struct Layer: Equatable, Sendable {
        public var face: Face
        public var opacity: Double
    }

    /// Where the running flip spring was released, and how fast it was turning.
    struct FlipRelease: Equatable, Sendable {
        var angle: Double
        var velocity: Double
        var at: Date
        var spring: SpringSpec
    }

    /// One ease-in-out run of the fade channel, adding `delta` over `duration`.
    struct FadeRun: Equatable, Sendable {
        var delta: Double
        var at: Date
        var duration: Double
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
    /// Where the fade channel is heading, and where it was when the incoming face began to fade in.
    public private(set) var fade: Double = 0
    public private(set) var fadeStart: Double = 0
    private var fadeBase: Double = 0
    private var runs: [FadeRun] = []

    /// Most faces a fade keeps frozen under the incoming one. Past this, the least visible goes.
    static let underLimit = 2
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

    /// The fade channel's value on screen at `now`.
    public func fadeValue(at now: Date) -> Double {
        fadeBase + runs.reduce(0) { $0 + $1.delta * TimingCurve.easeInOut.value(at: now.timeIntervalSince($1.at) / $1.duration) }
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

    /// When every running animation has finished.
    public var settleDate: Date {
        var date = Date.distantPast
        if let release {
            let time = release.spring.settlingTime(offset: release.angle - angle, velocity: release.velocity, within: Self.restAngle)
            date = max(date, release.at.addingTimeInterval(time))
        }
        for run in runs { date = max(date, run.at.addingTimeInterval(run.duration)) }
        return date
    }

    /// The faces whose images must stay decoded at `now`: those on screen, and while anything is
    /// still moving, every face it may show.
    public func needed(at now: Date) -> Set<Face> {
        var faces = Set(weights(at: now).keys)
        if now < settleDate {
            faces.formUnion([even, odd])
            faces.formUnion(under.map(\.face))
            if let incoming { faces.insert(incoming) }
        }
        return faces
    }

    // MARK: Changing

    /// Moves to `face` and returns whether the change cross-fades; otherwise it turns over. It
    /// fades when `prefersFade`, while a fade is still running, and after a fade while the card
    /// beneath it is still turning.
    @discardableResult
    public mutating func change(to face: Face, prefersFade: Bool, flip spring: SpringSpec, fadeDuration: Double, at now: Date) -> Bool {
        let flipNow = flipState(at: now)
        let fadeNow = fadeValue(at: now)
        let fadeRunning = incoming != nil && fadeFraction(at: fadeNow) < 1
        let cardAtRest = abs(flipNow.angle - angle) < Self.restAngle
        let fades = prefersFade || fadeRunning || (incoming != nil && !cardAtRest)
        for run in runs where now.timeIntervalSince(run.at) >= run.duration { fadeBase += run.delta }
        runs.removeAll { now.timeIntervalSince($0.at) >= $0.duration }

        if fades {
            // Freeze what is on screen and fade the new face in over it.
            if let incoming { under.append(Layer(face: incoming, opacity: fadeFraction(at: fadeNow))) }
            under = Self.pruned(under)
            incoming = face
            fadeStart = fadeNow
            fade += 1
            runs.append(FadeRun(delta: 1, at: now, duration: fadeDuration))
        } else {
            if let incoming {
                // A finished fade covers the card, which is at rest, so the card can take its face unseen.
                if Self.visibleHalfTurn(at: angle) % 2 == 0 { even = incoming } else { odd = incoming }
                self.incoming = nil
                under = []
            }
            // Replace the face turned away; the one facing the viewer stays.
            let shown = Self.visibleHalfTurn(at: flipNow.angle)
            if (shown + 1) % 2 == 0 { even = face } else { odd = face }
            release = FlipRelease(angle: flipNow.angle, velocity: flipNow.velocity, at: now, spring: spring)
            angle = Double(shown + 1) * 180
        }
        return fades
    }

    /// Drops layers hidden under an opaque one, then the least visible until at most `underLimit` remain.
    static func pruned(_ layers: [Layer]) -> [Layer] {
        var layers = layers
        if let opaque = layers.lastIndex(where: { $0.opacity >= 1 }) { layers.removeFirst(opaque) }
        while layers.count > underLimit {
            var uncovered = 1.0
            var shares: [Double] = []
            for layer in layers.reversed() {
                shares.insert(layer.opacity * uncovered, at: 0)
                uncovered *= 1 - layer.opacity
            }
            let least = shares.indices.min { shares[$0] < shares[$1] }!
            layers.remove(at: least)
        }
        return layers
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
