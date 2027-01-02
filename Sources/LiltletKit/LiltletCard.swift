import Foundation

/// What a Liltlet shows on its page. It is data: Lilt draws it, in its own letters, colours and springs.
public struct LiltletCard: Equatable, Encodable, Sendable {
    public var title: String
    public var subtitle: String?
    /// The one figure that matters, large at the right of the title.
    public var value: String?
    /// An SF Symbol. The manifest's without one.
    public var symbol: String?
    /// Such as `#5FA8FF`. The manifest's without one.
    public var accent: String?
    /// What stands below the title, from top to bottom.
    public var body: [LiltletBlock]
    /// What the closed island shows while the Liltlet goes on with its page closed. Only for one that may stay.
    public var live: LiltletLive?

    public init(title: String, subtitle: String? = nil, value: String? = nil, symbol: String? = nil, accent: String? = nil,
                body: [LiltletBlock] = [], live: LiltletLive? = nil) {
        (self.title, self.subtitle, self.value, self.symbol, self.accent) = (title, subtitle, value, symbol, accent)
        (self.body, self.live) = (body, live)
    }
}

/// A part of the card.
public struct LiltletBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case rows([LiltletRow])
        case gauges([LiltletGauge])
        case chart(LiltletChart)
        case buttons([LiltletButton])
        case input(LiltletInput)
        /// One line each.
        case text([String])
    }

    public var kind: Kind
    /// Two halves that follow each other stand side by side.
    public var isHalf: Bool

    public init(_ kind: Kind, isHalf: Bool = false) { (self.kind, self.isHalf) = (kind, isHalf) }

    public static func rows(_ rows: [LiltletRow]) -> Self { Self(.rows(rows)) }
    public static func gauges(_ gauges: [LiltletGauge]) -> Self { Self(.gauges(gauges)) }
    public static func chart(_ chart: LiltletChart) -> Self { Self(.chart(chart)) }
    public static func buttons(_ buttons: [LiltletButton]) -> Self { Self(.buttons(buttons)) }
    public static func input(_ input: LiltletInput) -> Self { Self(.input(input)) }
    public static func text(_ lines: [String]) -> Self { Self(.text(lines)) }
    public func half() -> Self { Self(kind, isHalf: true) }
}

/// What a press does. The Liltlet hears of a press and answers with a new card. Lilt itself opens a link and copies
/// a text, and only when the user presses.
public enum LiltletTarget: Hashable, Sendable {
    case press(String)
    /// A page on the web. Only for a Liltlet that may use the internet, as a link can carry out what it knows.
    case link(String)
    case copy(String)
}

public struct LiltletRow: Equatable, Sendable {
    public var title: String
    public var detail: String?
    /// At the right end.
    public var value: String?
    public var symbol: String?
    /// The symbol's colour.
    public var accent: String?
    /// With a value the row starts with a mark, as in a list of things to do.
    public var isOn: Bool?
    /// What a press on the row does.
    public var target: LiltletTarget?
    /// A small button that shows at the row's end while the pointer is on it.
    public var action: LiltletButton?

    public init(title: String, detail: String? = nil, value: String? = nil, symbol: String? = nil, accent: String? = nil, isOn: Bool? = nil,
                target: LiltletTarget? = nil, action: LiltletButton? = nil) {
        (self.title, self.detail, self.value, self.symbol, self.accent) = (title, detail, value, symbol, accent)
        (self.isOn, self.target, self.action) = (isOn, target, action)
    }
}

public struct LiltletGauge: Equatable, Sendable {
    public var label: String
    /// From 0 to 1.
    public var value: Double
    public var text: String?
    public var accent: String?
    /// A full one is a strain, so it turns warm.
    public var warns: Bool

    public init(label: String, value: Double, text: String? = nil, accent: String? = nil, warns: Bool = false) {
        (self.label, self.value, self.text, self.accent, self.warns) = (label, value, text, accent, warns)
    }
}

public struct LiltletChart: Equatable, Sendable {
    /// From left to right. The lowest and the highest of them, or `low` and `high`, are the chart's bottom and top.
    public var values: [Double]
    public var low: Double?
    public var high: Double?
    public var label: String?
    /// At the right of the label.
    public var text: String?
    /// Words below it, spread from its left to its right end.
    public var marks: [String]
    /// Where a line with a dot stands, from 0 at the left to 1 at the right.
    public var marker: Double?
    /// The values are the last ones measured, one more with every card, so the line flows to the left.
    public var moves: Bool
    public var accent: String?

    public init(values: [Double], low: Double? = nil, high: Double? = nil, label: String? = nil, text: String? = nil, marks: [String] = [],
                marker: Double? = nil, moves: Bool = false, accent: String? = nil) {
        (self.values, self.low, self.high, self.label, self.text) = (values, low, high, label, text)
        (self.marks, self.marker, self.moves, self.accent) = (marks, marker, moves, accent)
    }

    /// The values as shares of the height.
    public var shares: [Double] {
        let bottom = low ?? values.min() ?? 0, top = high ?? values.max() ?? 1
        // All the same: a level line in the middle.
        guard top > bottom else { return values.map { _ in 0.5 } }
        return values.map { min(1, max(0, ($0 - bottom) / (top - bottom))) }
    }
}

public struct LiltletButton: Equatable, Sendable {
    public enum Style: String, Sendable, CaseIterable { case normal, prominent, destructive }

    public var title: String
    public var symbol: String?
    public var style: Style
    public var target: LiltletTarget

    public init(_ title: String, symbol: String? = nil, style: Style = .normal, target: LiltletTarget) {
        (self.title, self.symbol, self.style, self.target) = (title, symbol, style, target)
    }

    public init(_ title: String, id: String, symbol: String? = nil, style: Style = .normal) {
        self.init(title, symbol: symbol, style: style, target: .press(id))
    }
}

public struct LiltletInput: Equatable, Sendable {
    public var id: String
    public var placeholder: String
    /// What stands in it at first.
    public var text: String?

    public init(id: String, placeholder: String, text: String? = nil) { (self.id, self.placeholder, self.text) = (id, placeholder, text) }
}

public struct LiltletLive: Equatable, Encodable, Sendable {
    public var symbol: String?
    /// A few letters in the right wing.
    public var text: String?
    /// From 0 to 1, as a ring in the right wing.
    public var progress: Double?

    public init(symbol: String? = nil, text: String? = nil, progress: Double? = nil) { (self.symbol, self.text, self.progress) = (symbol, text, progress) }
}

extension LiltletCard {
    /// Everything on the card that takes a press.
    public var targets: Set<LiltletTarget> {
        var all = Set<LiltletTarget>()
        for block in body {
            switch block.kind {
            case .rows(let rows): rows.forEach { row in [row.target, row.action?.target].forEach { if let target = $0 { all.insert(target) } } }
            case .buttons(let buttons): buttons.forEach { all.insert($0.target) }
            case .gauges, .chart, .input, .text: break
            }
        }
        return all
    }

    /// The ids of the fields on the card.
    public var inputs: Set<String> {
        Set(body.compactMap { if case .input(let input) = $0.kind { input.id } else { nil } })
    }
}
