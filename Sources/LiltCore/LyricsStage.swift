import Foundation

/// Where the lines of a song stand, from the top of the first one. The dots of a rest have room only while it lasts, so
/// the lines after it make way for them and close up again.
public struct LyricsStage: Equatable, Sendable {
    /// How tall each line is. An empty one has no height and no gap.
    public var heights: [Double]
    public var gap: Double
    public var dots: Double
    /// Where each line would stand without any dots.
    private let tops: [Double]

    public init(heights: [Double], gap: Double, dots: Double) {
        self.heights = heights
        self.gap = gap
        self.dots = dots
        var top = 0.0
        tops = heights.map { height in
            defer { top += height > 0 ? height + gap : 0 }
            return top
        }
    }

    /// What the song is at.
    public struct Moment: Hashable, Sendable {
        /// The line whose turn it is, or nil before the first.
        public var line: Int?
        /// Nobody sings for a while, and the dots say how long.
        public var isResting: Bool

        public init(line: Int?, isResting: Bool) {
            self.line = line
            self.isResting = isResting
        }
    }

    public func top(of line: Int, at moment: Moment) -> Double {
        tops[line] + (moment.isResting && line > moment.line ?? -1 ? dots + gap : 0)
    }

    /// Where the dots of this moment's rest stand.
    public func dotsTop(at moment: Moment) -> Double { moment.line.map { tops[$0] } ?? 0 }

    /// What is brought to the place where one reads: the line that is sung, the dots, or in a breath the line that comes next.
    /// After the last words these stay where they are.
    public func focus(at moment: Moment) -> Double {
        guard let line = moment.line else { return 0 }
        guard heights[line] == 0, !moment.isResting, !heights[line...].contains(where: { $0 > 0 }) else { return tops[line] }
        return heights[..<line].lastIndex { $0 > 0 }.map { tops[$0] } ?? 0
    }

    /// The last thing that can be brought to that place, for one who reads ahead.
    public var end: Double { heights.lastIndex { $0 > 0 }.map { tops[$0] } ?? 0 }

    /// The lines that stand between two heights.
    public func lines(from: Double, to: Double, at moment: Moment) -> [Int] {
        heights.indices.filter { heights[$0] > 0 && top(of: $0, at: moment) < to && top(of: $0, at: moment) + heights[$0] > from }
    }
}
