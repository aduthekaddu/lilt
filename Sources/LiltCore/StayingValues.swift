import Foundation

/// The values that two versions of a settings file have equally often. A preview of the change shows none of them, because one can be
/// a key. This holds wherever a value stands, so it needs no trust in how well the lines of the two were matched.
struct StayingValues {
    private let all: Set<String>
    /// The longest first, so none is left over in part.
    private let sorted: [String]
    /// Without its quotes in order, a file does not say where a value starts, so every place with the same letters counts.
    private let isBroken: Bool

    init(_ before: [String], _ after: [String], isBroken: Bool) {
        self.isBroken = isBroken
        var old = Self.counts(before), new = Self.counts(after)
        if isBroken {
            let texts = (before.joined(separator: "\n"), after.joined(separator: "\n"))
            for value in Set(old.keys).union(new.keys) {
                old[value] = texts.0.components(separatedBy: value).count
                new[value] = texts.1.components(separatedBy: value).count
            }
        }
        sorted = old.keys.filter { old[$0] == new[$0] && !Self.givesNothingAway($0) }.sorted { ($0.count, $0) > ($1.count, $1) }
        all = Set(sorted)
    }

    /// The line with `…` for every value that stays.
    func hidden(in line: String) -> String {
        guard !isBroken else { return sorted.reduce(line) { $0.replacingOccurrences(of: $1, with: "…") } }
        return line.replacing(Self.part) { part in
            !part.output.hasSuffix(":") && all.contains(Self.value(part.output)) ? part.output.hasPrefix("\"") ? "\"…\"" : "…" : part.output
        }
    }

    func isSeen(in line: String) -> Bool { hidden(in: line) != line }

    /// A text with the colon that makes it a name, or anything else between the signs.
    private static var part: Regex<Substring> { /"(?:[^"\\]|\\.)*"(?:\s*:)?|[^\s"\[\]{},:]+/ }

    private static func counts(_ lines: [String]) -> [String: Int] {
        lines.reduce(into: [:]) { all, line in
            for part in line.matches(of: Self.part) where !part.output.hasSuffix(":") { all[value(part.output), default: 0] += 1 }
        }
    }

    /// The same letters can be written in several ways.
    private static func value(_ part: Substring) -> String {
        (try? JSONSerialization.jsonObject(with: Data(part.utf8), options: .fragmentsAllowed)).map { "\($0)" } ?? String(part)
    }

    /// Too short for a key, or written by Lilt.
    private static func givesNothingAway(_ value: String) -> Bool {
        value.count < 5 || value == "command" || value.wholeMatch(of: /('[^']*\/lilt'|([^\s'"]*\/)?lilt)\s+hook(\s+--agent\s+[\w-]+|\s+--listen)*/) != nil
    }
}
