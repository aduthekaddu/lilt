import Foundation

/// A two-finger gesture on the open island: which axis it is, how far the page follows the
/// fingers, and whether letting go changes the page.
///
/// The page moves with the finger as soon as the gesture is clearly sideways. It never jumps to
/// the next page at a threshold. Letting go changes at most one page, and only when the drag has
/// passed about a third of the page or the release is a flick. Past the first or last page, and
/// past a full page of travel, the page resists and springs back. A second gesture that starts
/// while the first is still settling continues from where the page is.
public struct PageSwipe: Equatable, Sendable {
    public enum Axis: String, Equatable, Sendable {
        case none, undecided, horizontal, vertical
    }

    /// What `lilt state` reports, and what the view draws.
    public struct Snapshot: Equatable, Sendable {
        public var active: Bool
        public var axis: Axis
        public var offset: Double
        public var committed: Bool

        public init(active: Bool = false, axis: Axis = .none, offset: Double = 0, committed: Bool = false) {
            self.active = active
            self.axis = axis
            self.offset = offset
            self.committed = committed
        }
    }

    public enum Phase: Equatable, Sendable {
        case began, changed, ended, cancelled
    }

    /// One scroll sample. `dx` and `dy` are finger movement in points; positive x is to the right
    /// and positive y is downward. A sample with no phase is a mouse wheel and is ignored, as is
    /// anything marked `momentum`.
    public struct Sample: Equatable, Sendable {
        public var dx: Double
        public var dy: Double
        public var time: TimeInterval
        public var phase: Phase?
        public var momentum: Bool

        public init(dx: Double, dy: Double, time: TimeInterval, phase: Phase?, momentum: Bool = false) {
            self.dx = dx
            self.dy = dy
            self.time = time
            self.phase = phase
            self.momentum = momentum
        }
    }

    /// The page the gesture is moving, and how it should settle.
    public struct Context: Equatable, Sendable {
        public var width: Double
        /// A page sits before the anchor.
        public var canPrevious: Bool
        /// A page sits after the anchor.
        public var canNext: Bool
        public var reduceMotion: Bool
        /// The island's spring for this settle. Kept from the moment the fingers lift.
        public var spring: SpringSpec

        public init(width: Double, canPrevious: Bool, canNext: Bool, reduceMotion: Bool, spring: SpringSpec) {
            self.width = width
            self.canPrevious = canPrevious
            self.canNext = canNext
            self.reduceMotion = reduceMotion
            self.spring = spring
        }
    }

    public enum Outcome: Equatable, Sendable {
        case none
        /// Open or dismiss, once, the way a vertical swipe does.
        case vertical(SwipeDirection)
        /// Change one page. `next` is the following page (the finger moved left).
        case commit(next: Bool)
        /// The spring has reached its target.
        case arrived
    }

    /// The first movement that decides the axis, in points.
    static let lockDistance = 10.0
    /// Sideways when the horizontal part dominates by this much: `|dx| > ratio * |dy|`.
    static let horizontalRatio = 1.5
    /// A drag past this fraction of the page commits on release.
    static let commitFraction = 1.0 / 3.0
    /// A release faster than this, with `flickTravel` of movement the same way, also commits.
    static let flickSpeed = 500.0
    static let flickTravel = 30.0
    /// How long a pause before the lift drops the release speed to nothing.
    static let flickWindow = 0.08
    /// The iOS rubber-band coefficient: offset approaches the width and never reaches it.
    static let rubberCoefficient = 0.55
    /// Vertical recognition, the same distances the closed island already uses.
    static let verticalDistance = 26.0
    static let verticalRatio = 1.2

    private struct Mark: Equatable {
        var time: TimeInterval
        var raw: Double
    }

    private struct Settle: Equatable {
        var from: Double
        var target: Double
        var velocity: Double
        var start: TimeInterval
        var spring: SpringSpec
    }

    private var active = false
    private var axis: Axis = .none
    private var committed = false
    private var reduceMotion = false
    /// Page width locked when the gesture begins, so a resize mid-gesture cannot move the threshold.
    private var width = 1.0
    /// Where a gesture that does not take over the page should finish: 0, or one page width.
    private var restTarget = 0.0
    /// Visual offset when this gesture's fingers went down. A takeover keeps the settling position.
    private var base = 0.0
    private var fingerX = 0.0
    private var fingerY = 0.0
    private var visual = 0.0
    private var verticalSent = false
    private var lastTime: TimeInterval?
    private var marks: [Mark] = []
    private var settle: Settle?

    public init() {}

    public var snapshot: Snapshot {
        Snapshot(active: active, axis: axis, offset: reduceMotion ? 0 : visual, committed: committed)
    }

    public var isSettling: Bool { settle != nil }

    /// The page is sliding: sideways, motion is allowed, and the fingers are down or the spring is running.
    public var showsSlide: Bool {
        axis == .horizontal && !reduceMotion && (active || settle != nil)
    }

    /// Position at `time` while the spring is running; otherwise the current offset.
    public func offset(at time: TimeInterval) -> Double {
        guard let settle, !reduceMotion else { return reduceMotion ? 0 : visual }
        return settle.target + sprung(settle, at: time).offset
    }

    /// Feeds one sample. Momentum and mouse-wheel samples change nothing.
    @discardableResult
    public mutating func feed(_ sample: Sample, _ context: Context) -> Outcome {
        if sample.momentum || sample.phase == nil { return .none }
        guard sample.dx.isFinite, sample.dy.isFinite, sample.time.isFinite else { return .none }
        switch sample.phase {
        case .began:
            return begin(sample, context)
        case .changed:
            guard active else { return .none }
            guard lastTime.map({ sample.time >= $0 }) ?? true else { return .none }
            return move(sample, context)
        case .ended:
            guard active else { return .none }
            return finish(sample, context, cancel: false)
        case .cancelled:
            guard active else { return .none }
            return finish(sample, context, cancel: true)
        case nil:
            return .none
        }
    }

    /// Moves a running spring to `time`. Returns `.arrived` once, when it has come to rest.
    @discardableResult
    public mutating func advance(to time: TimeInterval) -> Outcome {
        guard let settle, !reduceMotion else { return .none }
        let step = sprung(settle, at: time)
        visual = settle.target + step.offset
        if abs(step.offset) < 0.5, abs(step.velocity) < 40 {
            visual = settle.target
            self.settle = nil
            if !active { axis = .none }
            return .arrived
        }
        return .none
    }

    /// Drops a finished gesture so the next one starts from the page now on screen.
    public mutating func rest() {
        self = PageSwipe()
    }

    // MARK: - Samples

    private mutating func begin(_ sample: Sample, _ context: Context) -> Outcome {
        if let settle {
            base = settle.target + sprung(settle, at: sample.time).offset
            visual = base
            self.settle = nil
        } else if !active {
            // A gesture that has arrived but not been cleared still sits at its target.
            // Starting again continues from there; a page at rest starts from zero.
            if abs(visual) <= 0.5 {
                base = 0
                visual = 0
                committed = false
                restTarget = 0
                width = max(context.width, 1)
            } else {
                base = visual
            }
        }
        active = true
        axis = .undecided
        fingerX = 0
        fingerY = 0
        verticalSent = false
        reduceMotion = context.reduceMotion
        lastTime = sample.time
        marks = [Mark(time: sample.time, raw: base)]
        return move(sample, context)
    }

    private mutating func move(_ sample: Sample, _ context: Context) -> Outcome {
        reduceMotion = context.reduceMotion
        fingerX += sample.dx
        fingerY += sample.dy
        lastTime = sample.time
        let raw = base + fingerX
        if sample.dx != 0 || sample.dy != 0 {
            marks.append(Mark(time: sample.time, raw: raw))
            if marks.count > 16 { marks.removeFirst(marks.count - 16) }
        }
        if axis == .undecided {
            let distance = hypot(fingerX, fingerY)
            if distance >= Self.lockDistance {
                axis = abs(fingerX) > Self.horizontalRatio * abs(fingerY) ? .horizontal : .vertical
            }
        }
        if axis == .horizontal {
            visual = displayed(raw, context)
        }
        return verticalIfNeeded()
    }

    private mutating func finish(_ sample: Sample, _ context: Context, cancel: Bool) -> Outcome {
        let vertical = move(sample, context)
        active = false
        let raw = base + fingerX
        let velocity = releaseVelocity(at: sample.time)
        if cancel {
            committed = false
            let settled = startSettle(to: 0, velocity: velocity, at: sample.time, context: context, committing: nil)
            return verticalOr(settled, vertical)
        }
        if axis == .horizontal {
            let goNext = raw < 0
            let travel = abs(raw)
            let past = travel > width * Self.commitFraction
            let sameWay = travel > 0 && (velocity < 0) == goNext
            let flick = abs(velocity) > Self.flickSpeed && travel >= Self.flickTravel && sameWay
            let allowed = goNext ? context.canNext : context.canPrevious
            if allowed, past || flick {
                committed = true
                let settled = startSettle(to: goNext ? -width : width, velocity: velocity, at: sample.time, context: context, committing: goNext)
                return verticalOr(settled, vertical)
            }
            committed = false
            let settled = startSettle(to: 0, velocity: velocity, at: sample.time, context: context, committing: nil)
            return verticalOr(settled, vertical)
        }
        // Vertical, or not enough movement to choose: finish where this interaction was already going.
        if abs(visual - restTarget) > 0.5 {
            let settled = startSettle(to: restTarget, velocity: 0, at: sample.time, context: context, committing: nil)
            return verticalOr(settled, vertical)
        }
        axis = .none
        return vertical
    }

    /// A page decision wins; otherwise a vertical open or dismiss on the same sample still fires.
    private func verticalOr(_ settled: Outcome, _ vertical: Outcome) -> Outcome {
        if case .none = settled, case .vertical = vertical { return vertical }
        return settled
    }

    private mutating func startSettle(to target: Double, velocity: Double, at time: TimeInterval,
                                      context: Context, committing: Bool?) -> Outcome {
        restTarget = target
        if context.reduceMotion {
            settle = nil
            visual = 0
            if let committing { return .commit(next: committing) }
            return .none
        }
        let from = visual
        if abs(from - target) < 0.5, abs(velocity) < 1 {
            visual = target
            settle = nil
            axis = .none
            if let committing { return .commit(next: committing) }
            return .arrived
        }
        settle = Settle(from: from, target: target, velocity: velocity, start: time, spring: context.spring)
        if let committing { return .commit(next: committing) }
        return .none
    }

    private func sprung(_ settle: Settle, at time: TimeInterval) -> (offset: Double, velocity: Double) {
        settle.spring.released(offset: settle.from - settle.target, velocity: settle.velocity, after: max(0, time - settle.start))
    }

    /// Finger speed across the last moments of movement. A pause before the lift is not a flick.
    private func releaseVelocity(at time: TimeInterval) -> Double {
        guard let last = marks.last, time - last.time <= Self.flickWindow else { return 0 }
        let window = marks.filter { last.time - $0.time <= Self.flickWindow }
        guard let first = window.first, last.time > first.time else { return 0 }
        return (last.raw - first.raw) / (last.time - first.time)
    }

    private mutating func verticalIfNeeded() -> Outcome {
        guard axis == .vertical, !verticalSent else { return .none }
        guard abs(fingerY) > Self.verticalDistance, abs(fingerY) > abs(fingerX) * Self.verticalRatio else { return .none }
        verticalSent = true
        return .vertical(fingerY > 0 ? .down : .up)
    }

    /// Offset that follows the finger, resisting where there is no page to reveal.
    private func displayed(_ raw: Double, _ context: Context) -> Double {
        if context.reduceMotion || raw == 0 { return 0 }
        let sign = raw < 0 ? -1.0 : 1.0
        let distance = abs(raw)
        let open = raw < 0 ? context.canNext : context.canPrevious
        if !open { return sign * Self.rubber(distance, width: width) }
        if distance <= width { return raw }
        return sign * (width + Self.rubber(distance - width, width: width))
    }

    /// `distance` maps into `0..<width`, quickly at first and then barely.
    static func rubber(_ distance: Double, width: Double) -> Double {
        let span = max(width, 1)
        let pulled = max(0, distance)
        return (1 - 1 / (pulled * rubberCoefficient / span + 1)) * span
    }
}
