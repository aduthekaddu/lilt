import Foundation

/// The values that two versions of a settings file have equally often. A preview of the change shows none of them, because one can be
/// a key. This holds wherever a value stands, so it needs no trust in how well the lines of the two were matched.
struct StayingValues {
    private let all: Set<String>
    /// Without its quotes in order, a file does not say where a value starts. Then every place with the same letters counts, however
    /// they are written. The longest first, so none is left over in part.
    private let letters: [String]?

    init(_ before: [String], _ after: [String], isBroken: Bool) {
        let old = Self.parts(before), new = Self.parts(after)
        guard isBroken else {
            all = Set(old.keys.filter { old[$0]?.count == new[$0]?.count && !Self.givesNothingAway($0) })
            letters = nil
            return
        }
        let texts = [before, after].map { $0.joined(separator: "\n") }
        let forms = old.merging(new) { $0 + $1 }.mapValues(Set.init).filter { value, forms in
            let counts = texts.map { text in forms.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 } }
            return counts[0] == counts[1] && !Self.givesNothingAway(value)
        }
        all = Set(forms.keys)
        letters = Set(forms.values.joined()).sorted { ($0.count, $0) > ($1.count, $1) }
    }

    /// The line with `…` for every value that stays.
    func hidden(in line: String) -> String {
        if let letters { return letters.reduce(line) { $0.replacingOccurrences(of: $1, with: "…") } }
        return line.replacing(Self.part) { part in
            !part.output.hasSuffix(":") && all.contains(Self.value(part.output)) ? part.output.hasPrefix("\"") ? "\"…\"" : "…" : part.output
        }
    }

    func isSeen(in line: String) -> Bool { hidden(in: line) != line }

    /// A text with the colon that makes it a name, or anything else between the signs.
    private static var part: Regex<Substring> { /"(?:[^"\\]|\\.)*"(?:\s*:)?|[^\s"\[\]{},:]+/ }

    /// Every value, with the letters of each place it stands at.
    private static func parts(_ lines: [String]) -> [String: [String]] {
        lines.reduce(into: [:]) { all, line in
            for part in line.matches(of: Self.part) where !part.output.hasSuffix(":") {
                let isText = part.output.count > 1 && part.output.hasPrefix("\"") && part.output.hasSuffix("\"")
                all[value(part.output), default: []].append(String(isText ? part.output.dropFirst().dropLast() : part.output))
            }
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
