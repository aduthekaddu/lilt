import Foundation

/// One pointer position during a drag, in screen points, at a time in seconds.
public struct DragSample: Equatable, Sendable {
    public var time: TimeInterval
    public var x: Double
    public var y: Double

    public init(time: TimeInterval, x: Double, y: Double) {
        self.time = time
        self.x = x
        self.y = y
    }
}

public enum ShakeSensitivity: String, Sendable, CaseIterable, Codable {
    case low, medium, high

    /// The shortest leg between two reversals that counts.
    public var legLength: Double {
        switch self {
        case .low: 34
        case .medium: 24
        case .high: 16
        }
    }

    /// Reversals needed inside `ShakeDetector.window`.
    public var reversals: Int {
        switch self {
        case .low: 4
        case .medium: 3
        case .high: 2
        }
    }
}

/// Recognises a shake during one drag: enough direction reversals on the dominant axis inside
/// the last `window` seconds, every leg long enough. Reports at most once; make a new one for each drag.
public struct ShakeDetector: Sendable {
    public static let window: TimeInterval = 0.5

    public let sensitivity: ShakeSensitivity
    public private(set) var hasShaken = false
    private var x: AxisLegs
    private var y: AxisLegs
    /// Recent samples, for comparing travel on the two axes.
    private var recent: [DragSample] = []

    public init(sensitivity: ShakeSensitivity = .medium) {
        self.sensitivity = sensitivity
        x = AxisLegs(legLength: sensitivity.legLength)
        y = AxisLegs(legLength: sensitivity.legLength)
    }

    /// Adds a sample and returns true on the one sample that completes a shake.
    public mutating func add(_ sample: DragSample) -> Bool {
        guard !hasShaken else { return false }
        if let last = recent.last, sample.time < last.time { return false }
        recent.append(sample)
        if let cutoff = recent.last.map({ $0.time - 2 * Self.window }),
           let firstKept = recent.firstIndex(where: { $0.time >= cutoff }), firstKept > 0 {
            recent.removeFirst(firstKept)
        }
        let xReversed = x.add(sample.x, at: sample.time)
        let yReversed = y.add(sample.y, at: sample.time)
        // Turning points are measured against now, not against each other, so old movement
        // plus one new leg is not a shake.
        x.expire(before: sample.time - Self.window)
        y.expire(before: sample.time - Self.window)
        // Reversals count only on the axis that carries most of the movement since the first of them.
        if xReversed, let since = x.shakeStart(needing: sensitivity.reversals) {
            let moved = travel(since: since)
            hasShaken = moved.x >= moved.y
        }
        if !hasShaken, yReversed, let since = y.shakeStart(needing: sensitivity.reversals) {
            let moved = travel(since: since)
            hasShaken = moved.y >= moved.x
        }
        return hasShaken
    }

    /// Path length on each axis from `time` to the latest sample.
    private func travel(since time: TimeInterval) -> (x: Double, y: Double) {
        var dx = 0.0, dy = 0.0
        var previous: DragSample?
        for sample in recent where sample.time >= time {
            if let previous {
                dx += abs(sample.x - previous.x)
                dy += abs(sample.y - previous.y)
            }
            previous = sample
        }
        return (dx, dy)
    }
}

/// Splits movement on one axis into legs. A leg ends at a turning point once the pointer has
/// come back from it by a full leg length, so jitter never counts and every leg is long enough.
struct AxisLegs: Sendable {
    let legLength: Double
    /// How far the pointer has been each way before the first leg is long enough. That leg may
    /// start at either end, not only where the drag began.
    private var low = Double.infinity
    private var high = -Double.infinity
    /// +1 or -1 once the first leg is long enough.
    private var direction: Double = 0
    private var extreme = 0.0
    private var extremeTime: TimeInterval = 0
    /// Times of confirmed turning points, oldest first.
    private(set) var reversals: [TimeInterval] = []

    init(legLength: Double) {
        self.legLength = legLength
    }

    /// Returns true when this position confirms a new reversal.
    mutating func add(_ position: Double, at time: TimeInterval) -> Bool {
        if direction == 0 {
            low = min(low, position)
            high = max(high, position)
            guard high - low >= legLength else { return false }
            direction = position == high ? 1 : -1
            extreme = position
            extremeTime = time
            return false
        }
        if (position - extreme) * direction > 0 {
            extreme = position
            extremeTime = time
            return false
        }
        guard (extreme - position) * direction >= legLength else { return false }
        reversals.append(extremeTime)
        if reversals.count > 8 { reversals.removeFirst() }
        direction = -direction
        extreme = position
        extremeTime = time
        return true
    }

    /// Forgets turning points earlier than `time`.
    mutating func expire(before time: TimeInterval) {
        reversals.removeAll { $0 < time }
    }

    /// The time of the first of the latest `count` reversals, if there are that many.
    func shakeStart(needing count: Int) -> TimeInterval? {
        guard count > 0, reversals.count >= count else { return nil }
        return reversals[reversals.count - count]
    }
}
