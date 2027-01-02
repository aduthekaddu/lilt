import Foundation

/// A line from a Liltlet to Lilt.
public enum LiltletMessage: Equatable, Sendable {
    /// `{"card": {…}}` takes the place of the card before it.
    case card(LiltletCard)
    /// `{"refuse": "No city called Atlantis"}` says what is wrong with the line that was typed last. It stays in its field.
    case refuse(String)

    /// The most bytes a line may have.
    public static let mostBytes = 64 * 1024

    public static func read(_ data: Data, access: LiltletAccess = LiltletAccess()) throws(LiltletProblem) -> LiltletMessage {
        try readAll(data, access: access).message
    }

    /// The same, with the names that Lilt does not know and passes over.
    public static func readAll(_ data: Data, access: LiltletAccess) throws(LiltletProblem) -> (message: LiltletMessage, unknown: [String]) {
        guard data.count <= mostBytes else { throw LiltletProblem("", "has \(data.count) bytes, and \(mostBytes) is the most") }
        let reader = try LiltletReader(data)
        if let refusal = try reader.words("refuse", most: 60) { return (.refuse(refusal), reader.leftOver()) }
        guard let card = try reader.object("card") else { throw LiltletProblem("", "has neither a \"card\" nor a \"refuse\"") }
        let made = try LiltletCard(card, access: access)
        reader.add(unknown: card.leftOver())
        return (.card(made), reader.leftOver())
    }
}

extension LiltletCard {
    init(_ reader: LiltletReader, access: LiltletAccess) throws(LiltletProblem) {
        self.init(title: try reader.neededWords("title", most: 60), subtitle: try reader.words("subtitle", most: 90), value: try reader.words("value", most: 12),
                  symbol: try reader.symbol(), accent: try reader.color())
        body = try reader.objects("body", most: 8) { (block) throws(LiltletProblem) in try LiltletBlock(block, access: access) }
        if let live = try reader.object("live") {
            guard access.stays else { throw reader.fail("live", "needs \"stays\": true in the manifest's access") }
            self.live = LiltletLive(symbol: try live.symbol(), text: try live.words("text", most: 7), progress: try live.share("progress"))
            reader.add(unknown: live.leftOver())
        }
        let height = LiltletLayout.height(of: self)
        guard height <= LiltletLayout.tallest else {
            throw reader.fail("body", "makes the card \(Int(height)) points tall, and \(Int(LiltletLayout.tallest)) is the most; leave something out or use \"half\"")
        }
        let inputs = body.filter { if case .input = $0.kind { true } else { false } }
        guard inputs.count == self.inputs.count else { throw reader.fail("body", "has two inputs with the same id") }
    }
}

extension LiltletBlock {
    init(_ reader: LiltletReader, access: LiltletAccess) throws(LiltletProblem) {
        func filled<Item>(_ name: String, _ items: [Item]) throws(LiltletProblem) -> [Item] {
            guard !items.isEmpty else { throw reader.fail(name, "is empty") }
            return items
        }
        let kind: Kind
        switch try reader.text("type") {
        case "rows":
            kind = .rows(try filled("rows", try reader.objects("rows", most: 8) { (row) throws(LiltletProblem) in try LiltletRow(row, access: access) }))
        case "gauges":
            kind = .gauges(try filled("gauges", try reader.objects("gauges", most: 4) { (gauge) throws(LiltletProblem) in
                guard let value = try gauge.share("value") else { throw gauge.fail("value", "is missing") }
                return LiltletGauge(label: try gauge.neededWords("label", most: 20), value: value, text: try gauge.words("text", most: 10),
                                    accent: try gauge.color(), warns: try gauge.flag("warns") ?? false)
            }))
        case "chart":
            let values = try reader.numbers("values", most: 240)
            guard values.count > 1 else { throw reader.fail("values", "needs two numbers or more") }
            var marks: [String] = []
            for mark in try reader.texts("marks", most: 7) { marks.append(LiltletText.clean(mark, most: 10) ?? "") }
            kind = .chart(LiltletChart(values: values, low: try reader.number("low"), high: try reader.number("high"), label: try reader.words("label", most: 40),
                                       text: try reader.words("text", most: 30), marks: marks, marker: try reader.share("marker"), moves: try reader.flag("moves") ?? false,
                                       accent: try reader.color()))
        case "buttons":
            kind = .buttons(try filled("buttons", try reader.objects("buttons", most: 4) { (button) throws(LiltletProblem) in try LiltletButton(button, access: access) }))
        case "input":
            guard let id = try reader.id() else { throw reader.fail("id", "is missing") }
            kind = .input(LiltletInput(id: id, placeholder: try reader.neededWords("placeholder", most: 40), text: try reader.words("text", most: 200)))
        case "text":
            var lines: [String] = []
            for line in try reader.texts("lines", most: 8) { lines.append(LiltletText.clean(line, most: 120) ?? "") }
            kind = .text(try filled("lines", lines))
        case let other?: throw reader.fail("type", "\"\(LiltletText.clean(other, most: 20) ?? "")\" is none of rows, gauges, chart, buttons, input and text")
        case nil: throw reader.fail("type", "is missing")
        }
        self.init(kind, isHalf: try reader.flag("half") ?? false)
    }
}

extension LiltletTarget {
    /// Nil when it names none.
    fileprivate static func read(_ reader: LiltletReader, access: LiltletAccess) throws(LiltletProblem) -> LiltletTarget? {
        let id = try reader.id(), link = try reader.text("link"), copy = try reader.text("copy")
        switch (id, link, copy) {
        case (nil, nil, nil): return nil
        case (let id?, nil, nil): return .press(id)
        case (nil, let link?, nil):
            guard access.internet else { throw reader.fail("link", "needs \"internet\": true in the manifest's access") }
            guard link.utf8.count <= 2000, let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false, url.user() == nil else {
                throw reader.fail("link", "must be an address on the web, such as https://example.com")
            }
            return .link(link)
        case (nil, nil, let copy?):
            guard !copy.isEmpty, copy.utf8.count <= 10_000 else { throw reader.fail("copy", "must have 1 to 10000 bytes") }
            return .copy(copy)
        default: throw LiltletProblem(reader.path(""), "can have only one of id, link and copy")
        }
    }
}

extension LiltletRow {
    fileprivate init(_ reader: LiltletReader, access: LiltletAccess) throws(LiltletProblem) {
        self.init(title: try reader.neededWords("title", most: 80), detail: try reader.words("detail", most: 60), value: try reader.words("value", most: 24),
                  symbol: try reader.symbol(), accent: try reader.color(), isOn: try reader.flag("on"), target: try LiltletTarget.read(reader, access: access))
        if let action = try reader.object("action") {
            self.action = try LiltletButton(action, access: access)
            guard self.action?.symbol != nil else { throw action.fail("symbol", "is missing; a row's action shows only its symbol") }
            reader.add(unknown: action.leftOver())
        }
    }
}

extension LiltletButton {
    fileprivate init(_ reader: LiltletReader, access: LiltletAccess) throws(LiltletProblem) {
        guard let target = try LiltletTarget.read(reader, access: access) else { throw reader.fail("id", "is missing; a link or a copy will do too") }
        let style: Style
        if let name = try reader.text("style") {
            guard let known = Style(rawValue: name) else { throw reader.fail("style", "is none of \(Style.allCases.map(\.rawValue).joined(separator: ", "))") }
            style = known
        } else {
            style = .normal
        }
        self.init(try reader.neededWords("title", most: 24), symbol: try reader.symbol(), style: style, target: target)
    }
}

// MARK: - Writing

/// What a Liltlet in Swift sends. Names with nothing to say are left out.
extension LiltletMessage: Encodable {
    private enum Name: String, CodingKey { case card, refuse }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        switch self {
        case .card(let card): try fields.encode(card, forKey: .card)
        case .refuse(let reason): try fields.encode(reason, forKey: .refuse)
        }
    }

    /// One line, with its end.
    public var line: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ((try? encoder.encode(self)) ?? Data("{}".utf8)) + Data("\n".utf8)
    }
}

extension LiltletInput {
    fileprivate enum Name: String, CodingKey { case id, placeholder, text }
}

extension LiltletGauge: Encodable {
    private enum Name: String, CodingKey { case label, value, text, accent, warns }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        try fields.encode(label, forKey: .label)
        try fields.encode(value, forKey: .value)
        try fields.encodeIfPresent(text, forKey: .text)
        try fields.encodeIfPresent(accent, forKey: .accent)
        if warns { try fields.encode(true, forKey: .warns) }
    }
}

extension LiltletTarget {
    fileprivate enum Name: String, CodingKey { case id, link, copy }

    fileprivate func write(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        switch self {
        case .press(let id): try fields.encode(id, forKey: .id)
        case .link(let link): try fields.encode(link, forKey: .link)
        case .copy(let text): try fields.encode(text, forKey: .copy)
        }
    }
}

extension LiltletButton: Encodable {
    private enum Name: String, CodingKey { case title, symbol, style }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        try fields.encode(title, forKey: .title)
        try fields.encodeIfPresent(symbol, forKey: .symbol)
        if style != .normal { try fields.encode(style.rawValue, forKey: .style) }
        try target.write(to: encoder)
    }
}

extension LiltletRow: Encodable {
    private enum Name: String, CodingKey { case title, detail, value, symbol, accent, on, action }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        try fields.encode(title, forKey: .title)
        try fields.encodeIfPresent(detail, forKey: .detail)
        try fields.encodeIfPresent(value, forKey: .value)
        try fields.encodeIfPresent(symbol, forKey: .symbol)
        try fields.encodeIfPresent(accent, forKey: .accent)
        try fields.encodeIfPresent(isOn, forKey: .on)
        try fields.encodeIfPresent(action, forKey: .action)
        try target?.write(to: encoder)
    }
}

extension LiltletChart {
    fileprivate enum Name: String, CodingKey { case values, low, high, label, text, marks, marker, moves, accent }
}

extension LiltletBlock: Encodable {
    private enum Name: String, CodingKey { case type, half, rows, gauges, buttons, lines }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Name.self)
        if isHalf { try fields.encode(true, forKey: .half) }
        func type(_ name: String) throws { try fields.encode(name, forKey: .type) }
        switch kind {
        case .rows(let rows):
            try type("rows")
            try fields.encode(rows, forKey: .rows)
        case .gauges(let gauges):
            try type("gauges")
            try fields.encode(gauges, forKey: .gauges)
        case .buttons(let buttons):
            try type("buttons")
            try fields.encode(buttons, forKey: .buttons)
        case .text(let lines):
            try type("text")
            try fields.encode(lines, forKey: .lines)
        case .input(let input):
            try type("input")
            var own = encoder.container(keyedBy: LiltletInput.Name.self)
            try own.encode(input.id, forKey: .id)
            try own.encode(input.placeholder, forKey: .placeholder)
            try own.encodeIfPresent(input.text, forKey: .text)
        case .chart(let chart):
            try type("chart")
            var own = encoder.container(keyedBy: LiltletChart.Name.self)
            try own.encode(chart.values, forKey: .values)
            try own.encodeIfPresent(chart.low, forKey: .low)
            try own.encodeIfPresent(chart.high, forKey: .high)
            try own.encodeIfPresent(chart.label, forKey: .label)
            try own.encodeIfPresent(chart.text, forKey: .text)
            if !chart.marks.isEmpty { try own.encode(chart.marks, forKey: .marks) }
            try own.encodeIfPresent(chart.marker, forKey: .marker)
            if chart.moves { try own.encode(true, forKey: .moves) }
            try own.encodeIfPresent(chart.accent, forKey: .accent)
        }
    }
}
