import Foundation

/// How a line that does not fit its frame scrolls while it is on screen.
///
/// It rests, eases to the end, rests, and eases back, then repeats. A line that fits, or Reduce
/// Motion, stays put. Nothing here runs a timer; the view sleeps for these intervals and only
/// while the line is visible.
public struct LineScroll: Equatable, Sendable {
    /// Pause at the start, and again at the far end, before the line moves.
    public static let rest: Double = 1.5
    /// Points per second while the line is moving. Slow enough to read.
    public static let speed: Double = 30
    public static let minimumTravel: Double = 1.2
    public static let maximumTravel: Double = 6

    /// How far the line sticks out past its frame, in points.
    public var overflow: Double

    public init(overflow: Double) {
        self.overflow = max(0, overflow)
    }

    /// Less than a point past the frame is already readable, so it does not move.
    public var moves: Bool { overflow >= 1 }

    /// Seconds one direction takes.
    public var travel: Double {
        guard moves else { return 0 }
        return min(Self.maximumTravel, max(Self.minimumTravel, overflow / Self.speed))
    }

    /// One pass: rest, move to the end, rest, move back. Several seconds for a line of ordinary length.
    public var cycle: Double { Self.rest + travel + Self.rest + travel }

    /// Distance from the start, from 0 up to `overflow`, `time` seconds after the line was shown.
    /// Reduce Motion and a line that fits stay at 0, which is the ellipsis the view already draws.
    public func offset(at time: Double, reduceMotion: Bool) -> Double {
        guard moves, !reduceMotion, time.isFinite, time > 0 else { return 0 }
        let span = cycle
        guard span > 0 else { return 0 }
        var t = time.truncatingRemainder(dividingBy: span)
        if t < 0 { t += span }
        if t < Self.rest { return 0 }
        t -= Self.rest
        if t < travel { return overflow * Self.ease(t / travel) }
        t -= travel
        if t < Self.rest { return overflow }
        t -= Self.rest
        if t < travel { return overflow * (1 - Self.ease(t / travel)) }
        return 0
    }

    /// Smooth start and stop. 0 at 0, 1 at 1.
    public static func ease(_ unit: Double) -> Double {
        let x = min(1, max(0, unit))
        return x * x * (3 - 2 * x)
    }
}
