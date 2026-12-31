import Foundation

/// The values that two versions of a settings file have equally often. A preview of the change shows none of them, because one can be
/// a key. This holds wherever a value stands, so it needs no trust in how well the lines of the two were matched.
struct StayingValues {
    private let all: Set<String>

    init(_ before: [String], _ after: [String]) {
        let old = Self.counts(before), new = Self.counts(after)
        all = Set(old.keys.filter { old[$0] == new[$0] && !Self.givesNothingAway($0) })
    }

    /// The line with `…` for every value that stays.
    func hidden(in line: String) -> String {
        var shown = "", start = line.startIndex
        for part in Self.parts(line) where all.contains(part.value) {
            shown += line[start..<part.place.lowerBound]
            shown += part.isText ? "\"…\"" : "…"
            start = part.place.upperBound
        }
        return shown + line[start...]
    }

    func isSeen(in line: String) -> Bool { Self.parts(line).contains { all.contains($0.value) } }

    private static func counts(_ lines: [String]) -> [String: Int] {
        lines.reduce(into: [:]) { all, line in for part in parts(line) { all[part.value, default: 0] += 1 } }
    }

    private struct Part {
        let place: Range<String.Index>
        let value: String
        let isText: Bool
    }

    /// The values of one line of JSON. A text before a colon is a name. It goes by bytes, because a quote and a sign that joins it are
    /// one letter to a string and two things to JSON.
    private static func parts(_ line: String) -> [Part] {
        let bytes = line.utf8, end = bytes.endIndex
        func isSpace(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
        var found: [Part] = [], at = bytes.startIndex
        while at < end {
            let start = at, isText = bytes[at] == UInt8(ascii: "\"")
            if isText {
                at = bytes.index(after: at)
                while at < end, bytes[at] != UInt8(ascii: "\"") { at = bytes.index(at, offsetBy: bytes[at] == UInt8(ascii: "\\") ? 2 : 1, limitedBy: end) ?? end }
                if at < end { at = bytes.index(after: at) }
                if bytes[at...].first(where: { !isSpace($0) }) == UInt8(ascii: ":") { continue }
            } else if isSpace(bytes[at]) || "[]{},:".utf8.contains(bytes[at]) {
                at = bytes.index(after: at)
                continue
            } else {
                while at < end, !isSpace(bytes[at]), !"[]{},:\"".utf8.contains(bytes[at]) { at = bytes.index(after: at) }
            }
            // The same letters can be written in several ways.
            let value = try? JSONSerialization.jsonObject(with: Data(bytes[start..<at]), options: .fragmentsAllowed)
            found.append(Part(place: start..<at, value: value.map { "\($0)" } ?? String(line[start..<at]), isText: isText))
        }
        return found
    }

    /// Too short for a key, or written by Lilt.
    private static func givesNothingAway(_ value: String) -> Bool {
        guard value.count >= 5, value != "command" else { return true }
        guard let own = value.wholeMatch(of: /(?:'[^']*\/lilt'|(?:[^\s'"]*\/)?lilt) hook --agent ([a-z]+)(?: --listen)?/) else { return false }
        return AgentHookTarget.allCases.contains { $0.argument == own.1 }
    }
}
