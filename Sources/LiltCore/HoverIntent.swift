import Foundation

/// Decides when a pointer that moved onto the island has come to rest on it.
///
/// The host feeds it the pointer's entry point and every movement sample while the pointer is
/// over the island, with timestamps it supplies. A pointer rests once it has moved onto the island
/// or on it, and has then stayed slower than `speedLimit` for `restDuration`. A fast
/// movement restarts the clock. An island that grows under a still pointer is an entry without
/// movement, so that pointer never rests until it moves. Movement after a pause of
/// `idleGap` starts afresh: speed is measured from there, and a new rest can follow. A pointer
/// that only creeps on, as under a finger lying on the trackpad, is still resting.
///
/// Mouse-moved events stop when the pointer stops, so the host also calls `check(at:)` at
/// `deadline`; that is how a pointer that stopped dead is seen to rest.
public struct HoverIntent: Equatable, Sendable {
    /// Points per second; slower counts as resting.
    public static let speedLimit = 120.0
    /// Speed is path length over at least this long, so single jittery events don't read as fast.
    static let window: TimeInterval = 0.05
    /// Without samples for this long, the next movement starts a new speed segment and a new rest.
    public static let idleGap: TimeInterval = 0.25

    public var restDuration: TimeInterval

    /// The height of the screen's top edge, while a pointer that is thrown against it has to rest for `overshootRest`
    /// longer. Someone who aims for a browser's tabs from below often ends up there, and goes down again after a
    /// moment. Nil without that guard.
    public var topEdge: Double?
    /// A pointer that takes no longer than this from the island's lower edge to the screen's was thrown.
    static let throwTime: TimeInterval = 0.08
    /// Added to `restDuration`.
    static let overshootRest: TimeInterval = 0.45

    private struct Sample: Equatable, Sendable {
        var x: Double
        var y: Double
        var time: TimeInterval
    }

    private var last: Sample?
    private var segmentStart: Sample?
    private var segmentLength = 0.0
    private var restingSince: TimeInterval?
    private var hasFired = false
    private var enteredAt = -TimeInterval.infinity
    /// The pointer was thrown against the top edge and is still there.
    private var overshot = false

    public init(restDuration: TimeInterval) {
        self.restDuration = restDuration
    }

    /// Whether the pointer is over the island, as far as this intent knows.
    public var isTracking: Bool { last != nil }

    /// The time at which the pointer will have rested long enough if it stays slow, or nil
    /// when it has not moved yet or has already rested.
    public var deadline: TimeInterval? {
        guard !hasFired, let restingSince else { return nil }
        return restingSince + restDuration + (overshot && topEdge != nil ? Self.overshootRest : 0)
    }

    private func isAtTopEdge(_ y: Double) -> Bool { topEdge.map { y >= $0 - 2 } ?? false }

    /// Where the pointer was last, as far as this intent knows.
    var place: (x: Double, y: Double)? { last.map { ($0.x, $0.y) } }

    /// The pointer is on the island now, at this point: it `moved` there, or the island came to it.
    public mutating func enter(x: Double, y: Double, at time: TimeInterval, moved: Bool = false) {
        let sample = Sample(x: x, y: y, time: time)
        last = sample
        segmentStart = sample
        segmentLength = 0
        restingSince = moved ? time : nil
        hasFired = false
        enteredAt = time
        overshot = moved && isAtTopEdge(y)
    }

    public mutating func exit() {
        last = nil
        segmentStart = nil
        segmentLength = 0
        restingSince = nil
        hasFired = false
    }

    /// Feeds a movement sample. Returns true once, on the sample that completes a rest.
    public mutating func move(x: Double, y: Double, at time: TimeInterval) -> Bool {
        let sample = Sample(x: x, y: y, time: time)
        guard let previous = last, let start = segmentStart else {
            // A sample without an entry (AppKit can order them either way): treat it as the entry.
            enter(x: x, y: y, at: time, moved: true)
            return check(at: time)
        }
        let step = ((x - previous.x) * (x - previous.x) + (y - previous.y) * (y - previous.y)).squareRoot()
        // A sample that goes nowhere is no movement, so a pause still counts from the last one that did.
        guard step > 0 else { return check(at: time) }
        last = sample
        if !isAtTopEdge(y) {
            overshot = false
        } else if !isAtTopEdge(previous.y), time - enteredAt <= Self.throwTime {
            overshot = true
        }

        if time - previous.time > Self.idleGap, hasFired || step > Self.speedLimit * Self.window {
            // A long gap would make any jump read as slow, and a pointer that already rested
            // would never arm again. Treat this as the start of a new movement.
            segmentStart = sample
            segmentLength = 0
            restingSince = time
            hasFired = false
            return false
        }
        segmentLength += step
        let elapsed = time - start.time
        if segmentLength > Self.speedLimit * max(elapsed, Self.window) {
            restingSince = time
            hasFired = false
            segmentStart = sample
            segmentLength = 0
            return false
        }
        if restingSince == nil { restingSince = time }
        if elapsed >= Self.window {
            segmentStart = sample
            segmentLength = 0
        }
        return check(at: time)
    }

    /// Returns true once, when called at or after `deadline`.
    public mutating func check(at time: TimeInterval) -> Bool {
        guard let deadline, time >= deadline - 1e-9 else { return false }
        hasFired = true
        return true
    }

    /// Takes back a rest the host did not act on, so the next movement, however slow, starts
    /// the clock again. Without this only a fast movement or a pause would.
    public mutating func withdrawRest() {
        guard hasFired else { return }
        hasFired = false
        restingSince = nil
    }
}
