import Foundation

/// A damped spring in SwiftUI's terms: `response` is the period of the undamped
/// oscillation and `dampingRatio` is ζ (1 is critically damped).
public struct SpringSpec: Equatable, Sendable, Codable {
    public var response: Double
    public var dampingRatio: Double

    public init(response: Double, dampingRatio: Double) {
        self.response = response
        self.dampingRatio = dampingRatio
    }

    public var angularFrequency: Double { 2 * .pi / response }

    /// Normalized step response: position at time `t` moving from 0 to 1 from rest.
    public func value(at t: Double) -> Double {
        1 + released(offset: -1, velocity: 0, after: max(0, t)).offset
    }

    /// Peak overshoot past the target as a fraction of the distance travelled.
    public var overshoot: Double {
        guard dampingRatio < 1 else { return 0 }
        return exp(-.pi * dampingRatio / (1 - dampingRatio * dampingRatio).squareRoot())
    }

    /// Time after which the motion stays within `tolerance` of the target.
    public func settlingTime(tolerance: Double = 0.02) -> Double {
        settlingTime(offset: -1, velocity: 0, within: tolerance, step: 0.0005)
    }

    /// Duration and bounce as used by `Spring(duration:bounce:)`, for display in settings.
    public var bounce: Double { dampingRatio <= 1 ? 1 - dampingRatio : 1 - 1 / dampingRatio }

    /// Offset from the target and velocity `t` seconds after the spring is released `offset` from
    /// its target while moving at `velocity`. SwiftUI retargets a running spring this way: from
    /// where it is, keeping its velocity.
    public func released(offset x0: Double, velocity v0: Double, after t: Double) -> (offset: Double, velocity: Double) {
        guard t > 0 else { return (x0, v0) }
        let w = angularFrequency
        let z = dampingRatio
        if z < 1 {
            let wd = w * (1 - z * z).squareRoot()
            let a = x0, b = (v0 + z * w * x0) / wd
            let decay = exp(-z * w * t)
            let c = cos(wd * t), s = sin(wd * t)
            return (decay * (a * c + b * s), decay * (-z * w * (a * c + b * s) + wd * (b * c - a * s)))
        }
        if z == 1 {
            let a = x0, b = v0 + w * x0
            let decay = exp(-w * t)
            return ((a + b * t) * decay, (b - w * (a + b * t)) * decay)
        }
        let root = (z * z - 1).squareRoot()
        let r1 = -w * (z - root), r2 = -w * (z + root)
        let c1 = (v0 - r2 * x0) / (r1 - r2), c2 = x0 - c1
        return (c1 * exp(r1 * t) + c2 * exp(r2 * t), r1 * c1 * exp(r1 * t) + r2 * c2 * exp(r2 * t))
    }

    /// Time after which a spring released as in `released(offset:velocity:after:)` stays within
    /// `within` of its target.
    public func settlingTime(offset: Double, velocity: Double, within: Double) -> Double {
        settlingTime(offset: offset, velocity: velocity, within: within, step: 0.001)
    }

    private func settlingTime(offset x0: Double, velocity v0: Double, within: Double, step: Double) -> Double {
        let horizon = 6.0
        guard within > 0, response > 0, dampingRatio > 0 else { return horizon }
        guard let bound = envelopeBound(offset: x0, velocity: v0, within: within) else { return step }
        let upper = min(horizon, bound)
        var k = Int((upper / step).rounded(.up))
        let maxK = Int((horizon / step).rounded(.down))
        if Double(maxK) * step >= horizon { k = min(k, maxK - 1) } else { k = min(k, maxK) }
        while k > 0 {
            if abs(released(offset: x0, velocity: v0, after: Double(k) * step).offset) > within {
                return Double(k + 1) * step
            }
            k -= 1
        }
        return step
    }

    /// Exact analytic upper bound past which `|released(x0, v0, t).offset| <= within` for all `t`.
    /// Nil when the envelope never exceeds `within`.
    private func envelopeBound(offset x0: Double, velocity v0: Double, within: Double) -> Double? {
        let w = angularFrequency
        let z = dampingRatio
        if z < 1 {
            let wd = w * (1 - z * z).squareRoot()
            let a = x0, b = (v0 + z * w * x0) / wd
            let amp = hypot(a, b)
            guard amp > within else { return nil }
            return log(amp / within) / (z * w)
        }
        if z == 1 {
            let a = x0, b = v0 + w * x0
            let amp = abs(a) + abs(b) / w
            guard amp > within else { return nil }
            return 2 * log(amp / within) / w
        }
        let root = (z * z - 1).squareRoot()
        let r1 = -w * (z - root), r2 = -w * (z + root)
        let c1 = (v0 - r2 * x0) / (r1 - r2), c2 = x0 - c1
        let amp = abs(c1) + abs(c2)
        guard amp > within else { return nil }
        return log(amp / within) / (-r1)
    }
}

/// A cubic Bézier timing curve from (0, 0) to (1, 1), as used by SwiftUI's timing-curve animations.
public struct TimingCurve: Equatable, Sendable {
    public var x1: Double, y1: Double, x2: Double, y2: Double

    public init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2)
    }

    /// SwiftUI's `easeInOut`.
    public static let easeInOut = TimingCurve(0.42, 0, 0.58, 1)

    /// Progress (0 to 1) at `fraction` of the duration.
    public func value(at fraction: Double) -> Double {
        if fraction <= 0 { return 0 }
        if fraction >= 1 { return 1 }
        let x = fraction
        func bezier(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
            3 * (1 - s) * (1 - s) * s * p1 + 3 * (1 - s) * s * s * p2 + s * s * s
        }
        // Bisection: the curve's x is monotonic in s for control points inside the unit square.
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if bezier(mid, x1, x2) < x { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, y1, y2)
    }
}

/// The few springs every Lilt surface uses. Keeping the vocabulary this small is what
/// makes separate surfaces feel like one object.
public enum MotionToken: String, Sendable, CaseIterable {
    case open, close, shift, hud, content, micro
    /// The island giving way to two fingers. Short enough to stay under them, and it hands its speed on to the next spring.
    case follow
    /// A cover turning over to the next track's artwork, and the bars easing to its tint.
    case flip
}

/// How content with no counterpart in the next presentation enters and leaves. Elements
/// that exist in both travel on the silhouette's spring instead.
public struct ContentFade: Equatable, Sendable {
    /// Blur, in points, at the start of an entrance and the end of an exit.
    public var blur: Double
    /// Entering content settles its opacity and blur on this spring, starting with the silhouette.
    public var enter: SpringSpec
    /// Leaving content eases out over this long, so it is gone before a collapse reaches it.
    public var exit: Double
}

/// How content that replaces other content in the same place swaps: a peek's or an open page's
/// words that change (`MotionSystem.textReplace`), and one page body of the open island giving
/// way to another (`MotionSystem.pageSwap`). On the presentation's spring old and new cross-fade
/// together and both stay clearly drawn for a fifth of a second or more; instead the old content
/// eases out quickly and the new one starts easing in a moment after it, while the old is mostly
/// gone. The two overlap briefly, but at most a faint trace of the old shows under the new.
public struct ContentSwap: Equatable, Sendable {
    /// Blur, in points, of the content leaving at the end of its exit and of the content entering at its start.
    public var blur: Double
    /// The old content eases out (SwiftUI's `easeOut`) over this long.
    public var exit: Double
    /// The new content waits this long, then eases out to full opacity over `enter`.
    public var enterDelay: Double
    public var enter: Double

    /// SwiftUI's `easeOut`.
    public static let curve = TimingCurve(0, 0, 0.58, 1)

    /// Opacity of the old content `t` seconds into the change.
    public func outgoingOpacity(at t: Double) -> Double {
        1 - Self.curve.value(at: t / exit)
    }

    /// Opacity of the new content `t` seconds into the change.
    public func incomingOpacity(at t: Double) -> Double {
        Self.curve.value(at: (t - enterDelay) / enter)
    }

    /// When the change is over.
    public var duration: Double { max(exit, enterDelay + enter) }

    /// Changes of one line closer together than this are a stream of updates (a script reporting
    /// "Linking 34%", "Linking 35%"… every 50 ms), not new words to read.
    public static let streamWindow: TimeInterval = 0.25

    /// Whether a change of a line `sinceLastChange` seconds after its previous change shows at
    /// once instead of swapping, so text that keeps changing stays readable rather than forever
    /// waiting to fade in. nil: the line had not changed before. A negative interval means the
    /// clock went back, and counts as a pause.
    public static func showsAtOnce(sinceLastChange: TimeInterval?) -> Bool {
        guard let since = sinceLastChange, since >= 0 else { return false }
        return since < streamWindow
    }

    /// Whether a swap that started `sinceStart` seconds ago is still drawing.
    public func isRunning(sinceStart: TimeInterval?) -> Bool {
        guard let since = sinceStart, since >= 0 else { return false }
        return since < duration
    }
}

/// How a line shows words that changed in place (`TextChanges`).
public enum TextUpdate: Equatable, Sendable {
    /// After a pause: the old words leave quickly and the new ones start fading in a moment
    /// after, over the last faint trace of the old (`ContentSwap`).
    case swap
    /// The next change of a stream while the swap that began it is still running: the new words
    /// take the swap's place at once, at full opacity, and the half-entered words leave on the
    /// swap's quick exit.
    case cut
    /// A change in a stream once nothing is fading: the words change where they are, at once.
    case inPlace
}

/// The changes of one line of text so far, deciding how each new one shows.
public struct TextChanges: Equatable, Sendable {
    /// Bumped by every swap and cut; the line's view takes it as its identity, so each one is a
    /// new view with a transition, and an in-place change keeps the view.
    public private(set) var generation = 0
    /// The current generation arrived by a cut, so it is inserted at once rather than faded in.
    public private(set) var arrivesAtOnce = false
    private var lastChange: Date?
    private var swapStarted: Date?

    public init() {}

    /// The line's words changed at `now`; `timing` is the swap a change after a pause uses.
    @discardableResult
    public mutating func changed(at now: Date, timing: ContentSwap) -> TextUpdate {
        defer { lastChange = now }
        let update: TextUpdate
        if !ContentSwap.showsAtOnce(sinceLastChange: lastChange.map { now.timeIntervalSince($0) }) {
            update = .swap
            swapStarted = now
        } else if timing.isRunning(sinceStart: swapStarted.map { now.timeIntervalSince($0) }) {
            update = .cut
            swapStarted = nil
        } else {
            update = .inPlace
        }
        if update != .inPlace {
            generation += 1
            arrivesAtOnce = update == .cut
        }
        return update
    }
}

public struct MotionPreset: Equatable, Sendable, Codable {
    public var name: String
    /// Multiplies every response: below 1 is quicker.
    public var responseScale: Double
    /// Added to every damping ratio: negative is bouncier.
    public var dampingOffset: Double

    public init(name: String, responseScale: Double, dampingOffset: Double) {
        self.name = name
        self.responseScale = responseScale
        self.dampingOffset = dampingOffset
    }

    public static let gentle = MotionPreset(name: "Gentle", responseScale: 1.15, dampingOffset: 0.08)
    public static let balanced = MotionPreset(name: "Balanced", responseScale: 1, dampingOffset: 0)
    public static let snappy = MotionPreset(name: "Snappy", responseScale: 0.84, dampingOffset: 0.04)
    public static let lively = MotionPreset(name: "Lively", responseScale: 0.92, dampingOffset: -0.1)
    public static let playful = MotionPreset(name: "Playful", responseScale: 0.90, dampingOffset: -0.14)
    public static let all = [gentle, balanced, snappy, lively, playful]
}

public struct MotionSystem: Equatable, Sendable {
    public var preset: MotionPreset
    public var reduceMotion: Bool

    public init(preset: MotionPreset = .balanced, reduceMotion: Bool = false) {
        self.preset = preset
        self.reduceMotion = reduceMotion
    }

    public static func base(_ token: MotionToken) -> SpringSpec {
        switch token {
        case .open: SpringSpec(response: 0.40, dampingRatio: 0.74)
        case .close: SpringSpec(response: 0.34, dampingRatio: 0.95)
        case .shift: SpringSpec(response: 0.36, dampingRatio: 0.80)
        case .hud: SpringSpec(response: 0.30, dampingRatio: 0.78)
        case .content: SpringSpec(response: 0.28, dampingRatio: 1.0)
        case .micro: SpringSpec(response: 0.22, dampingRatio: 0.72)
        case .follow: SpringSpec(response: 0.12, dampingRatio: 1.0)
        case .flip: SpringSpec(response: 0.45, dampingRatio: 1.0)
        }
    }

    /// Longest a track change keeps the previous cover on screen while its own artwork loads.
    public static let artworkWait: TimeInterval = 1
    /// Cover changes that do not turn over (Reduce Motion, or to or from the placeholder)
    /// cross-fade over this long.
    public static let artworkCrossFade: TimeInterval = 0.25

    /// Short ease for button hover highlights; instantaneous under Reduce Motion.
    public var hoverDuration: TimeInterval { reduceMotion ? 0.01 : 0.10 }

    public var contentFade: ContentFade {
        ContentFade(blur: reduceMotion ? 0 : 3, enter: spring(.content), exit: 0.12)
    }

    /// Text replaced in place. The same with every preset, since it is not a movement; Reduce
    /// Motion keeps the timing and drops the blur.
    public var textReplace: ContentSwap {
        ContentSwap(blur: reduceMotion ? 0 : 2, exit: 0.08, enterDelay: 0.04, enter: 0.16)
    }

    /// One page body of the open island replacing another, and the shared elements of either page
    /// that have no counterpart on the other. Slower than a word swap, since a whole layout
    /// changes, but on the same rule. The silhouette's resize and the elements that travel keep
    /// their springs. The same with every preset; Reduce Motion keeps the timing and drops the blur.
    public var pageSwap: ContentSwap {
        ContentSwap(blur: reduceMotion ? 0 : 2, exit: 0.1, enterDelay: 0.05, enter: 0.2)
    }

    /// How a progress ring moves to a new value; nil sets it at once. With Reduce Motion a ring
    /// that ticks every second would otherwise never stop moving.
    public var progressSpring: SpringSpec? {
        reduceMotion ? nil : SpringSpec(response: 0.4 * preset.responseScale, dampingRatio: 1)
    }

    public func spring(_ token: MotionToken) -> SpringSpec {
        let base = Self.base(token)
        if reduceMotion {
            return SpringSpec(response: min(base.response, 0.25), dampingRatio: 1)
        }
        // Closing and content never bounce, whatever the preset: a collapse that wobbles reads as a glitch.
        // Nor does a cover turning over, which would show its edge rocking back and forth.
        let floor = (token == .close || token == .content) ? 0.92 : 0.5
        let damping = min(1.2, max(floor, base.dampingRatio + preset.dampingOffset))
        let critical = token == .content || token == .flip || token == .follow
        return SpringSpec(response: base.response * preset.responseScale, dampingRatio: critical ? 1 : damping)
    }

    /// The spring for a change of presentation. Growing uses `open`, shrinking `close`,
    /// same-size swaps `shift`, and anything involving a HUD uses `hud`.
    public static func token(from old: Presentation.Kind, to new: Presentation.Kind) -> MotionToken {
        if old == new { return .shift }
        if old == .hud || new == .hud { return .hud }
        return new > old ? .open : .close
    }
}
