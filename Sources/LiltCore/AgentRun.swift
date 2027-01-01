import Foundation

/// What the tune of a turn is made from: its tool calls, as far as a tune can tell them apart.
/// It holds no name, no word and no file of the work.
public struct AgentRun: Equatable, Sendable {
    /// One call, or one of several in a long turn.
    public struct Beat: Equatable, Sendable {
        public var work: AgentWork
        /// 0...1: how much it did, as the height of its bar.
        public var weight: Double
        public var isFailed: Bool
        /// An agent working for the session did it.
        public var isHelper: Bool
        /// Seconds since the call before it ended.
        public var time: TimeInterval

        public init(_ work: AgentWork, weight: Double, isFailed: Bool = false, isHelper: Bool = false, time: TimeInterval = 4) {
            (self.work, self.weight, self.isFailed, self.isHelper, self.time) = (work, weight, isFailed, isHelper, time)
        }
    }

    /// How the turn ended.
    public enum Ending: Sendable { case done, failed, stopped }

    /// A turn of three hundred calls takes no more room, here or in the ear, than one of sixty.
    public static let maximumBeats = 64

    public private(set) var beats: [Beat] = []
    public private(set) var calls = 0
    /// How many calls one beat stands for.
    private var stride = 1
    /// The time of the calls that are not kept, for the next one that is.
    private var skipped: TimeInterval = 0
    private var lastEnd: Date?

    public init() {}

    public init(_ beats: [Beat]) {
        for beat in beats { record(beat) }
    }

    /// - Parameter start: When the turn started, for its first call.
    public mutating func record(_ step: AgentStep, start: Date, end: Date) {
        let time = max(0, end.timeIntervalSince(lastEnd ?? start))
        lastEnd = max(lastEnd ?? end, end)
        record(Beat(step.work, weight: step.weight, isFailed: step.outcome == .failed, isHelper: step.isHelper, time: time))
    }

    /// A long turn keeps every second, fourth or eighth call, so its mix of work and failures stays what it was.
    private mutating func record(_ beat: Beat) {
        var beat = beat
        beat.time += skipped
        calls += 1
        // A turn with failures never sounds as if it had none.
        let isFirstFailure = beat.isFailed && !beats.contains { $0.isFailed }
        guard (calls - 1) % stride == 0 || isFirstFailure else { skipped = beat.time; return }
        if beats.count >= Self.maximumBeats { beat.time += thin() }
        beats.append(beat)
        skipped = 0
    }

    /// A wait after the last kept call belongs to the incoming call.
    private mutating func thin() -> TimeInterval {
        stride *= 2
        var kept: [Beat] = [], rest: TimeInterval = 0
        for index in beats.indices {
            let isFirstFailure = beats[index].isFailed && !kept.contains { $0.isFailed }
            guard index % 2 == 0 || isFirstFailure else { rest += beats[index].time; continue }
            kept.append(beats[index])
            kept[kept.count - 1].time += rest
            rest = 0
        }
        beats = kept
        return rest
    }
}
