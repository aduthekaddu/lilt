import Foundation

/// A JSON text that takes on a new value while every part that stays the same keeps its bytes: the order of its
/// keys, its spacing, and numbers and letters as they were written. Settings files belong to someone else.
struct JSONText {
    enum Problem: Error, Equatable {
        case notJSON
        /// The new text does not say exactly what it should. A key that is in the file twice does that.
        case notCertain
    }

    private indirect enum Node {
        case object([Member], Range<Int>), array([Node], Range<Int>), leaf(Range<Int>)

        var range: Range<Int> { switch self { case .object(_, let range), .array(_, let range), .leaf(let range): range } }
    }

    private struct Member {
        let key: String
        let start: Int
        let value: Node
    }

    private struct Edit {
        let range: Range<Int>
        let text: String
    }

    private let bytes: [UInt8]
    private var place = 0
    private var edits: [Edit] = []

    private let isOurs: (Any) -> Bool

    private init(_ data: Data, isOurs: @escaping (Any) -> Bool = { _ in false }) { (bytes, self.isOurs) = (Array(data), isOurs) }

    /// `data` with `root` as its value.
    /// - Parameter isOurs: An item of a list that never becomes another one. It goes, or it changes into one that is ours too.
    static func rewritten(_ data: Data, to root: [String: Any], isOurs: @escaping (Any) -> Bool = { _ in false }) throws -> Data {
        let old = data.allSatisfy(isSpace) ? [:] : value(of: data)
        guard let old else { throw Problem.notJSON }
        if isSame(old, root) { return data }
        guard !old.isEmpty else { return Data((written(root, indent: "", unit: "  ", isRoot: true) + "\n").utf8) }
        var text = JSONText(data, isOurs: isOurs)
        let node = try text.read()
        try text.change(node, from: old, to: root)
        let new = text.applied
        // Whatever goes wrong above, a file never gets a text that says something else.
        guard let result = value(of: new), isSame(result, root) else { throw Problem.notCertain }
        return new
    }

    /// Whether this file can be read in one way only: JSON in the letters every editor uses, and no key that is there twice.
    static func isPlain(_ data: Data) -> Bool {
        if data.allSatisfy(isSpace) { return true }
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0), value(of: data) != nil else { return false }
        var text = JSONText(data)
        return (try? text.read()) != nil
    }

    static func value(of data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    static func isSame(_ one: Any, _ other: Any) -> Bool { NSArray(object: one).isEqual(to: [other]) }
    static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }

    // MARK: - Reading

    /// The text is known to be JSON, so this only finds where its parts are.
    private mutating func read() throws -> Node {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { place = 3 }
        return try value()
    }

    private mutating func value() throws -> Node {
        skipSpace()
        let start = place
        switch byte {
        case UInt8(ascii: "{"):
            var members: [Member] = []
            try list(until: UInt8(ascii: "}")) { text in
                let start = text.place
                let key = try text.string()
                text.skipSpace()
                try text.take(UInt8(ascii: ":"))
                guard !members.contains(where: { $0.key == key }) else { throw Problem.notCertain }
                members.append(Member(key: key, start: start, value: try text.value()))
            }
            return .object(members, start..<place)
        case UInt8(ascii: "["):
            var items: [Node] = []
            try list(until: UInt8(ascii: "]")) { items.append(try $0.value()) }
            return .array(items, start..<place)
        case UInt8(ascii: "\""):
            _ = try string()
        default:
            while let byte, !Self.isSpace(byte), !",]}".utf8.contains(byte) { place += 1 }
            guard place > start else { throw Problem.notJSON }
        }
        return .leaf(start..<place)
    }

    private mutating func list(until end: UInt8, _ item: (inout JSONText) throws -> Void) throws {
        place += 1
        skipSpace()
        while byte != end {
            try item(&self)
            skipSpace()
            if byte == end { break }
            try take(UInt8(ascii: ","))
            skipSpace()
        }
        place += 1
    }

    private mutating func string() throws -> String {
        let start = place
        try take(UInt8(ascii: "\""))
        while let byte, byte != UInt8(ascii: "\"") { place += byte == UInt8(ascii: "\\") ? 2 : 1 }
        try take(UInt8(ascii: "\""))
        let list = Data("[".utf8) + bytes[start..<place] + Data("]".utf8)
        guard let text = ((try? JSONSerialization.jsonObject(with: list)) as? [String])?.first else { throw Problem.notJSON }
        return text
    }

    private var byte: UInt8? { place < bytes.count ? bytes[place] : nil }
    private mutating func skipSpace() { while let byte, Self.isSpace(byte) { place += 1 } }
    private mutating func take(_ expected: UInt8) throws {
        guard byte == expected else { throw Problem.notJSON }
        place += 1
    }

    // MARK: - Changing

    private mutating func change(_ node: Node, from old: Any, to new: Any) throws {
        if Self.isSame(old, new) { return }
        switch (node, old, new) {
        case (.object(let members, let range), let old as [String: Any], let new as [String: Any]):
            for member in members {
                if let before = old[member.key], let after = new[member.key] { try change(member.value, from: before, to: after) }
            }
            let known = Set(members.map(\.key))
            replace(in: range, parts: members.map { $0.start..<$0.value.range.upperBound }, stays: members.map { new[$0.key] != nil },
                    adding: new.keys.filter { !known.contains($0) }.sorted().map { (Self.quoted($0) + ": ", new[$0]!) })
        case (.array(let items, let range), let old as [Any], let new as [Any]) where items.count == old.count:
            guard let (stays, pairs) = matched(old, new) else { return edits.append(Edit(range: range, text: Self.written(new, indent: indent(at: range.lowerBound), unit: unit))) }
            for (before, after) in pairs { try change(items[before], from: old[before], to: new[after]) }
            replace(in: range, parts: items.map(\.range), stays: stays, adding: new.suffix(new.count - stays.count { $0 }).map { ("", $0) })
        default:
            edits.append(Edit(range: node.range, text: Self.written(new, indent: indent(at: node.range.lowerBound), unit: unit)))
        }
    }

    /// Which items of `old` stay, and what each of them becomes, when the rest of `new` only comes after them. Nil when it does not.
    private func matched(_ old: [Any], _ new: [Any]) -> (stays: [Bool], pairs: [(Int, Int)])? {
        var stays = old.map { _ in false }, pairs: [(Int, Int)] = [], next = 0
        for (index, item) in old.enumerated() where next < new.count {
            // An item that is gone gives its place to the next one, and an item that changed keeps it.
            let isGone = !Self.isSame(item, new[next]) && (isOurs(item) && !isOurs(new[next]) || old[(index + 1)...].contains { Self.isSame($0, new[next]) })
            if isGone { continue }
            let isLikeIt = (item is [String: Any] && new[next] is [String: Any]) || (item is [Any] && new[next] is [Any])
            guard Self.isSame(item, new[next]) || isLikeIt else { return nil }
            stays[index] = true
            pairs.append((index, next))
            next += 1
        }
        return (stays, pairs)
    }

    /// Takes parts out of a list and puts new ones at its end, each with the comma it needs.
    private mutating func replace(in list: Range<Int>, parts: [Range<Int>], stays: [Bool], adding: [(name: String, value: Any)]) {
        let inside = list.lowerBound + 1..<list.upperBound - 1
        guard let first = stays.firstIndex(of: true) else {
            guard !parts.isEmpty || !adding.isEmpty else { return }
            // Nothing of what was in it is left.
            let outer = indent(at: list.lowerBound), line = isOneLine ? "" : newline + outer
            let own = isOneLine ? "" : line + unit
            let text = adding.map { own + $0.name + Self.written($0.value, indent: outer + unit, unit: unit, newline: isOneLine ? nil : newline) }.joined(separator: ",")
            return edits.append(Edit(range: inside, text: adding.isEmpty ? "" : text + line))
        }
        for index in parts.indices where !stays[index] {
            edits.append(Edit(range: index < first ? parts[index].lowerBound..<parts[index + 1].lowerBound : parts[index - 1].upperBound..<parts[index].upperBound, text: ""))
        }
        guard !adding.isEmpty else { return }
        var gap = String(decoding: bytes[inside.lowerBound..<parts[0].lowerBound], as: UTF8.self)
        if let line = gap.lastIndex(where: \.isNewline) { gap = String(gap[line...]) } else if !isOneLine { gap = " " }
        let own = gap.filter { !$0.isNewline }
        let isOnLines = gap.contains(where: \.isNewline)
        let text = adding.map { "," + gap + $0.name + Self.written($0.value, indent: own, unit: unit, newline: isOnLines ? newline : nil) }.joined()
        edits.append(Edit(range: parts.last!.upperBound..<parts.last!.upperBound, text: text))
    }

    private var applied: Data {
        var result = Data(), from = 0
        // A part that is taken out and one that is added after it meet at the same place, in this order.
        for edit in edits.enumerated().sorted(by: { ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset) }).map(\.element) {
            result += bytes[from..<max(from, edit.range.lowerBound)]
            result += Data(edit.text.utf8)
            from = max(from, edit.range.upperBound)
        }
        return result + bytes[from...]
    }

    // MARK: - Writing

    private var newline: String { zip(bytes, bytes.dropFirst()).contains { $0 == 0x0D && $1 == 0x0A } ? "\r\n" : "\n" }
    /// Written by a program that saves room.
    private var isOneLine: Bool { !bytes.reversed().drop(while: Self.isSpace).contains(0x0A) }

    /// How far each level of this file is moved in.
    private var unit: String {
        guard let line = bytes.firstIndex(of: 0x0A) else { return "  " }
        let space = bytes[(line + 1)...].drop { $0 == 0x0A || $0 == 0x0D }.prefix { $0 == 0x20 || $0 == 0x09 }
        return space.isEmpty || space.count > 8 ? "  " : String(decoding: space, as: UTF8.self)
    }

    /// The blanks before the line that `place` is in.
    private func indent(at place: Int) -> String {
        let start = bytes[..<place].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        return String(decoding: bytes[start..<place].prefix { $0 == 0x20 || $0 == 0x09 }, as: UTF8.self)
    }

    /// Lists of lists go on lines of their own, and one hook stays on one line, so a person can read what was added.
    static func written(_ value: Any, indent: String, unit: String, newline: String? = "\n", isRoot: Bool = false) -> String {
        switch value {
        case let object as [String: Any]:
            guard !object.isEmpty else { return "{}" }
            let isOpen = isRoot || object.values.allSatisfy { ($0 as? [Any])?.isEmpty == false || ($0 as? [String: Any])?.isEmpty == false }
            let inner = indent + unit
            let parts = object.keys.sorted().map { quoted($0) + ": " + written(object[$0]!, indent: inner, unit: unit, newline: isOpen ? newline : nil) }
            guard isOpen, let newline else { return "{" + parts.joined(separator: ", ") + "}" }
            return "{" + parts.map { newline + inner + $0 }.joined(separator: ",") + newline + indent + "}"
        case let list as [Any]:
            return "[" + list.map { written($0, indent: indent, unit: unit, newline: nil) }.joined(separator: ", ") + "]"
        default:
            let list = (try? JSONSerialization.data(withJSONObject: [value], options: .withoutEscapingSlashes)) ?? Data("[null]".utf8)
            return String(decoding: list.dropFirst().dropLast(), as: UTF8.self)
        }
    }

    static func quoted(_ text: String) -> String { written(text, indent: "", unit: "") }
}
