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
        guard t > 0 else { return 0 }
        let w = angularFrequency
        let z = dampingRatio
        if z < 1 {
            let wd = w * (1 - z * z).squareRoot()
            return 1 - exp(-z * w * t) * (cos(wd * t) + (z * w / wd) * sin(wd * t))
        }
        if z == 1 {
            return 1 - exp(-w * t) * (1 + w * t)
        }
        let wd = w * (z * z - 1).squareRoot()
        return 1 - exp(-z * w * t) * (cosh(wd * t) + (z * w / wd) * sinh(wd * t))
    }

    /// Peak overshoot past the target as a fraction of the distance travelled.
    public var overshoot: Double {
        guard dampingRatio < 1 else { return 0 }
        return exp(-.pi * dampingRatio / (1 - dampingRatio * dampingRatio).squareRoot())
    }

    /// Time after which the motion stays within `tolerance` of the target.
    public func settlingTime(tolerance: Double = 0.02) -> Double {
        let step = 0.0005
        var lastOutside = 0.0
        var t = 0.0
        while t < 6 {
            if abs(value(at: t) - 1) > tolerance { lastOutside = t }
            t += step
        }
        return lastOutside + step
    }

    /// Duration and bounce as used by `Spring(duration:bounce:)`, for display in settings.
    public var bounce: Double { dampingRatio <= 1 ? 1 - dampingRatio : 1 - 1 / dampingRatio }
}

/// The few springs every Lilt surface uses. Keeping the vocabulary this small is what
/// makes separate surfaces feel like one object.
public enum MotionToken: String, Sendable, CaseIterable {
    case open, close, shift, hud, content, micro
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
    public static let lively = MotionPreset(name: "Lively", responseScale: 0.92, dampingOffset: -0.1)
    public static let all = [gentle, balanced, lively]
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
        case .flip: SpringSpec(response: 0.45, dampingRatio: 1.0)
        }
    }

    /// Longest a track change keeps the previous cover on screen while its own artwork loads.
    public static let artworkWait: TimeInterval = 1
    /// Cover changes that do not turn over (Reduce Motion, or to or from the placeholder)
    /// cross-fade over this long.
    public static let artworkCrossFade: TimeInterval = 0.25

    public var contentFade: ContentFade {
        ContentFade(blur: reduceMotion ? 0 : 3, enter: spring(.content), exit: 0.12)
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
        let critical = token == .content || token == .flip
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
