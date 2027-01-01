import Foundation

/// Reads a [Lyricsfile](https://github.com/tranxuanthang/lyricsfile), in which lrclib.net keeps the words that have a
/// time each. The format is YAML and still a draft. Lilt reads the plain form that the server and its editor write: a row
/// for each key, and nothing that goes over several rows. The same words also come as LRC with a time for each line, so any
/// other file is best left alone.
extension SyncedLyrics {
    /// A line or a word.
    private struct Piece {
        var text = "", start: Int?, end: Int?, words: [Piece] = []
    }

    /// Nil for anything but version 1.0 in that form, and without a single line that has words.
    public init?(lyricsfile: String) {
        guard let pieces = Self.pieces(lyricsfile) else { return nil }
        var lines: [Line] = [], sungUntil = 0
        for piece in pieces.sorted(by: { ($0.start ?? 0) < ($1.start ?? 0) }).prefix(Self.maximumLines) {
            guard let start = piece.start, start >= 0, piece.words.allSatisfy({ $0.start != nil }) else { return nil }
            // A file of lines alone has an empty one where the singer rests.
            if !lines.isEmpty, sungUntil > 0, Self.seconds(start - sungUntil) >= Self.shortestRest { lines.append(Line(time: Self.seconds(sungUntil), text: "")) }
            let text = String(piece.text.trimmingCharacters(in: .whitespaces).prefix(Self.maximumLineLength))
            lines.append(Line(time: Self.seconds(start), text: text, cues: Self.cues(piece.words, in: text, until: piece.end)))
            sungUntil = max(sungUntil, piece.end ?? piece.words.last?.end ?? .max)
        }
        self.init(sorted: Array(lines.prefix(Self.maximumLines)))
    }

    private static func seconds(_ milliseconds: Int) -> TimeInterval { Double(milliseconds) / 1000 }

    /// How far the singer is at the start and at the end of each word. None when the words are not those of the line, or
    /// go back in time.
    private static func cues(_ words: [Piece], in text: String, until end: Int?) -> [Cue] {
        var cues: [Cue] = [], sung = 0
        for (index, word) in words.enumerated() {
            let letters = word.text.trimmingCharacters(in: .whitespaces)
            guard let start = word.start, !letters.isEmpty else { continue }
            let rest = text.dropFirst(sung), space = rest.prefix(while: \.isWhitespace).count
            guard rest.dropFirst(space).hasPrefix(letters) else { return [] }
            if cues.last?.time != seconds(start) { cues.append(Cue(time: seconds(start), characters: sung + space)) }
            sung += space + letters.count
            let next = index + 1 < words.count ? words[index + 1].start : nil
            // Two words at once are one light.
            guard let end = [word.end ?? next ?? end, next].compactMap(\.self).min() else { continue }
            cues.append(Cue(time: seconds(end), characters: sung))
        }
        return isInOrder(cues) ? cues : []
    }

    /// The rows under `lines`, or nil for a file in any other form.
    private static func pieces(_ file: String) -> [Piece]? {
        var pieces: [Piece] = [], section = "", version: String?, column = 0, isInWords = false
        for row in file.split(whereSeparator: \.isNewline) {
            let indent = row.prefix { $0 == " " }.count, isItem = row.dropFirst(indent).hasPrefix("- ")
            guard let (key, value) = pair(row.dropFirst(indent + (isItem ? 2 : 0))) else {
                if section == "lines" { return nil }
                continue
            }
            if indent == 0, !isItem {
                section = key
                if key == "version" { version = text(value) }
                if key == "lines", !value.isEmpty { return nil }
                continue
            }
            // Nobody has said yet which way it moves the words.
            if section == "metadata", key == "offset_ms", Int(value) != 0 { return nil }
            guard section == "lines" else { continue }
            // Where the key begins says whose it is.
            let place = indent + (isItem ? 2 : 0)
            if pieces.isEmpty { column = place }
            let isWord = place > column
            switch (isItem, isWord) {
            case (true, false): pieces.append(Piece()); isInWords = false
            case (true, true) where isInWords: pieces[pieces.count - 1].words.append(Piece())
            case (false, false) where !pieces.isEmpty: isInWords = false
            case (false, true) where isInWords && pieces.last?.words.isEmpty == false: break
            default: return nil
            }
            guard place >= column else { return nil }
            func set<Value>(_ part: WritableKeyPath<Piece, Value>, _ value: Value) {
                let line = pieces.count - 1
                if isWord { pieces[line].words[pieces[line].words.count - 1][keyPath: part] = value } else { pieces[line][keyPath: part] = value }
            }
            switch key {
            case "text":
                guard let text = text(value) else { return nil }
                set(\.text, text)
            case "start_ms", "end_ms":
                guard let moment = Int(value) else { return nil }
                set(key == "start_ms" ? \.start : \.end, moment)
            case "words" where !isWord && (value.isEmpty || value == "[]"): isInWords = true
            default: break
            }
        }
        return version == "1.0" ? pieces : nil
    }

    /// "key: value".
    private static func pair(_ row: Substring) -> (key: String, value: String)? {
        guard let colon = row.firstIndex(of: ":"), row[..<colon].allSatisfy({ $0.isLetter || $0 == "_" }), colon > row.startIndex else { return nil }
        let value = row[row.index(after: colon)...]
        guard value.isEmpty || value.first == " " else { return nil }
        return (String(row[..<colon]), value.trimmingCharacters(in: .whitespaces))
    }

    /// The text of a value in one row, quoted or not.
    private static func text(_ value: String) -> String? {
        switch value.first {
        // JSON writes such a text in the same way, but for a few rare signs.
        case "\"": try? JSONDecoder().decode(String.self, from: Data(value.utf8))
        case "'": value.count > 1 && value.last == "'" ? value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") : nil
        case let first? where "|>&*!%@`[]{},#?-".contains(first) && (value.count == 1 || !"?-".contains(first)): nil
        default: value
        }
    }
}
