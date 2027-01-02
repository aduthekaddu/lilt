import Foundation

/// Why Lilt does not take something a Liltlet says, and where in it that is: `card.body[1].rows[0].title: is missing`.
public struct LiltletProblem: Error, Equatable, Sendable, CustomStringConvertible {
    public var place: String
    public var reason: String

    public init(_ place: String, _ reason: String) { (self.place, self.reason) = (place, reason) }

    public var description: String { place.isEmpty ? reason : "\(place): \(reason)" }
}

/// JSON from a Liltlet.
enum LiltletValue: Decodable, Equatable {
    case none, flag(Bool), number(Double), text(String), list([LiltletValue]), object([String: LiltletValue])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .none
        } else if let flag = try? value.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let text = try? value.decode(String.self) {
            self = .text(text)
        } else if let list = try? value.decode([LiltletValue].self) {
            self = .list(list)
        } else {
            self = .object(try value.decode([String: LiltletValue].self))
        }
    }
}

/// An object in what a Liltlet said, read name by name. It remembers which names were asked for, so a misspelt one is found.
final class LiltletReader {
    private let fields: [String: LiltletValue]
    private let place: String
    private var read = Set<String>()
    /// The names nobody asked for, here and in everything inside.
    private(set) var unknown: [String] = []

    init(_ data: Data) throws(LiltletProblem) {
        guard let value = try? JSONDecoder().decode(LiltletValue.self, from: data), case .object(let fields) = value else {
            throw LiltletProblem("", "is not a JSON object")
        }
        (self.fields, place) = (fields, "")
    }

    private init(_ fields: [String: LiltletValue], at place: String) { (self.fields, self.place) = (fields, place) }

    func path(_ name: String) -> String { place.isEmpty ? name : name.isEmpty ? place : "\(place).\(name)" }

    func fail(_ name: String, _ reason: String) -> LiltletProblem { LiltletProblem(path(name), reason) }

    private func value(_ name: String) -> LiltletValue? {
        read.insert(name)
        return fields[name].flatMap { $0 == .none ? nil : $0 }
    }

    func has(_ name: String) -> Bool { value(name) != nil }

    /// Words for the card, cleaned and cut to `most` letters.
    func words(_ name: String, most: Int) throws(LiltletProblem) -> String? {
        try text(name).flatMap { LiltletText.clean($0, most: most) }
    }

    func neededWords(_ name: String, most: Int) throws(LiltletProblem) -> String {
        guard let words = try words(name, most: most) else { throw fail(name, "is missing") }
        return words
    }

    /// A text exactly as it was written.
    func text(_ name: String) throws(LiltletProblem) -> String? {
        switch value(name) {
        case nil: return nil
        case .text(let text): return text
        // A count or a price without quotes is what it says.
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        default: throw fail(name, "must be a text")
        }
    }

    func number(_ name: String) throws(LiltletProblem) -> Double? {
        switch value(name) {
        case nil: return nil
        case .number(let number) where number.isFinite: return number
        default: throw fail(name, "must be a number")
        }
    }

    /// A share from 0 to 1. A little more or less is how sums come out.
    func share(_ name: String) throws(LiltletProblem) -> Double? {
        guard let number = try number(name) else { return nil }
        guard (-0.01...1.01).contains(number) else { throw fail(name, "must be from 0 to 1") }
        return min(1, max(0, number))
    }

    func flag(_ name: String) throws(LiltletProblem) -> Bool? {
        switch value(name) {
        case nil: return nil
        case .flag(let flag): return flag
        default: throw fail(name, "must be true or false")
        }
    }

    /// What a press or a typed line names the control by.
    func id(_ name: String = "id") throws(LiltletProblem) -> String? {
        guard let id = try text(name) else { return nil }
        guard !id.isEmpty, id.utf8.count <= 200 else { throw fail(name, "must have 1 to 200 letters") }
        return id
    }

    func symbol(_ name: String = "symbol") throws(LiltletProblem) -> String? {
        guard let symbol = try text(name) else { return nil }
        guard !symbol.isEmpty, symbol.count <= 64, symbol.unicodeScalars.allSatisfy({ "abcdefghijklmnopqrstuvwxyz0123456789.".unicodeScalars.contains($0) }) else {
            throw fail(name, "is no name of an SF Symbol")
        }
        return symbol
    }

    func color(_ name: String = "accent") throws(LiltletProblem) -> String? {
        guard let color = try text(name) else { return nil }
        guard color.count == 7, color.hasPrefix("#"), UInt32(color.dropFirst(), radix: 16) != nil else { throw fail(name, "must be a colour such as #5FA8FF") }
        return color.uppercased()
    }

    func texts(_ name: String, most: Int) throws(LiltletProblem) -> [String] {
        try list(name, most: most).enumerated().map { (index, item) throws(LiltletProblem) in
            guard case .text(let text) = item else { throw fail("\(name)[\(index)]", "must be a text") }
            return text
        }
    }

    func numbers(_ name: String, most: Int) throws(LiltletProblem) -> [Double] {
        try list(name, most: most).enumerated().map { (index, item) throws(LiltletProblem) in
            guard case .number(let number) = item, number.isFinite, abs(number) < 1e15 else { throw fail("\(name)[\(index)]", "must be a number") }
            return number
        }
    }

    func object(_ name: String) throws(LiltletProblem) -> LiltletReader? {
        switch value(name) {
        case nil: return nil
        case .object(let fields): return LiltletReader(fields, at: path(name))
        default: throw fail(name, "must be an object")
        }
    }

    /// Reads each object of a list with `make`, and keeps what nobody asked for in them.
    func objects<Item>(_ name: String, most: Int, _ make: (LiltletReader) throws(LiltletProblem) -> Item) throws(LiltletProblem) -> [Item] {
        try list(name, most: most).enumerated().map { (index, item) throws(LiltletProblem) in
            guard case .object(let fields) = item else { throw fail("\(name)[\(index)]", "must be an object") }
            let reader = LiltletReader(fields, at: path("\(name)[\(index)]"))
            let made = try make(reader)
            unknown += reader.leftOver()
            return made
        }
    }

    private func list(_ name: String, most: Int) throws(LiltletProblem) -> [LiltletValue] {
        switch value(name) {
        case nil: return []
        case .list(let list):
            guard list.count <= most else { throw fail(name, "has \(list.count) entries, and \(most) is the most") }
            return list
        default: throw fail(name, "must be a list")
        }
    }

    /// The names nobody asked for. Lilt passes them over, so that a newer Liltlet still works.
    func leftOver() -> [String] { unknown + fields.keys.filter { !read.contains($0) }.sorted().map(path) }
    func add(unknown names: [String]) { unknown += names }
}
