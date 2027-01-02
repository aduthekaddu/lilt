import Foundation

/// How much room a card takes, in points at the Standard open size. The island is as tall as the card on it, and a
/// Liltlet hears at once that a card is too tall, not from someone who sees it cut off.
public enum LiltletLayout {
    public static let width = 450.0
    /// The symbol, the title with its line below, and the figure.
    public static let heading = 42.0
    /// Space above each block.
    public static let gap = 12.0
    /// Space between two halves.
    public static let halfGap = 18.0
    /// The most a card may take.
    public static let tallest = 288.0

    public static let row = 24.0, gauge = 32.0, button = 26.0, input = 28.0, line = 17.0
    public static let chart = (label: 16.0, line: 44.0, marks: 14.0)
    /// Letters end so far above their line's edge. When they are the last, the card is so much shorter, and the space below it looks as wide as below a button.
    static let foot = 4.0

    /// The blocks as they stand below each other, one or two side by side.
    public static func lines(of body: [LiltletBlock]) -> [[LiltletBlock]] {
        var lines: [[LiltletBlock]] = []
        for block in body {
            if block.isHalf, let last = lines.last, last.count == 1, last[0].isHalf { lines[lines.count - 1].append(block) } else { lines.append([block]) }
        }
        return lines
    }

    public static func height(of block: LiltletBlock) -> Double {
        switch block.kind {
        case .rows(let rows): Double(rows.count) * row
        case .gauges: gauge
        case .chart(let chart): (chart.label == nil && chart.text == nil ? 0 : Self.chart.label) + Self.chart.line + (chart.marks.isEmpty ? 0 : Self.chart.marks)
        case .buttons: button
        case .input: input
        case .text(let lines): Double(lines.count) * line
        }
    }

    public static func height(of card: LiltletCard) -> Double {
        let lines = lines(of: card.body)
        let endsWithText = lines.last?.allSatisfy { if case .text = $0.kind { true } else { false } } ?? false
        return lines.reduce(heading) { $0 + gap + ($1.map(height).max() ?? 0) } - (endsWithText ? foot : 0)
    }
}
