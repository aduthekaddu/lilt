import AppKit
import LiltCore

/// A line of a song as it is set: broken into rows, and each word with its place. The light runs through it, so every
/// word is a picture of its own.
struct SetLine: Equatable {
    struct Word: Equatable {
        var text: String
        /// The place in the line's own frame, from the top left.
        var x: CGFloat
        var row: Int
        var width: CGFloat
        /// Its first character in the line, and the one after its last.
        var characters: Range<Int>
        /// How far the light has gone when it reaches the word, over all the rows before.
        var start: CGFloat
    }

    struct Row: Equatable {
        /// Its left end in the line's own frame.
        var x: CGFloat
        var width: CGFloat
        /// How far the light has gone when it reaches the row.
        var start: CGFloat
    }

    var words: [Word] = []
    var rows: [Row] = []
    let font: NSFont
    /// The room it was set for.
    let width: CGFloat
    let characters: Int
    var rowHeight: CGFloat
    var height: CGFloat
    /// How far the light goes from one end to the other.
    var length: CGFloat
    /// Arabic and Hebrew stand at the right, and the light runs the other way.
    var isRightToLeft: Bool

    init(_ text: String, font: NSFont, width: CGFloat) {
        self.font = font
        self.width = width
        characters = text.count
        rowHeight = ceil(font.ascender - font.descender + font.leading)
        isRightToLeft = Self.runsRightToLeft(text)
        let set = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(set), end = set.length
        var from = 0, run: CGFloat = 0
        while from < end {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, from, Double(width)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: from, length: count))
            let room = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            let inset = isRightToLeft ? width - room : 0
            for range in Self.words(in: text, from: from, to: from + count) {
                let place = NSRange(range, in: text)
                let edges = [place.location, NSMaxRange(place)].map { CTLineGetOffsetForStringIndex(line, $0, nil) }
                let left = edges.min()!, wide = edges.max()! - left
                let first = text.distance(from: text.startIndex, to: range.lowerBound)
                words.append(Word(text: String(text[range]), x: inset + left, row: rows.count, width: wide,
                                  characters: first..<(first + text.distance(from: range.lowerBound, to: range.upperBound)),
                                  start: run + (isRightToLeft ? room - left - wide : left)))
            }
            rows.append(Row(x: inset, width: room, start: run))
            run += room
            from += count
        }
        length = run
        height = CGFloat(rows.count) * rowHeight
    }

    private static func words(in text: String, from: Int, to: Int) -> [Range<String.Index>] {
        guard let row = Range(NSRange(location: from, length: to - from), in: text) else { return [] }
        return text[row].split(whereSeparator: \.isWhitespace).map { $0.startIndex..<$0.endIndex }
    }

    private static func runsRightToLeft(_ text: String) -> Bool {
        let first = text.unicodeScalars.first { $0.properties.isAlphabetic }
        return first.map { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) } ?? false
    }

    /// How far the light has gone when it has lit `count` characters.
    func distance(lit count: Double) -> CGFloat {
        guard let word = words.last(where: { Double($0.characters.lowerBound) <= count }) else { return 0 }
        let share = (count - Double(word.characters.lowerBound)) / Double(max(1, word.characters.count))
        return word.start + word.width * min(1, share)
    }

    /// Where the middle of the light's edge is when `lit` of the line, a share, is lit. The edge begins outside the line
    /// and leaves it at the end.
    func front(lit: Double, edge: CGFloat) -> CGFloat {
        distance(lit: lit * Double(characters)) + edge * (lit - 0.5)
    }

    /// How much of the light a word has as a whole.
    static func reached(_ word: Word, front: CGFloat, edge: CGFloat) -> Double {
        let x = min(1, max(0, (front - word.start - word.width / 2) / edge + 0.5))
        return x * x * (3 - 2 * x)
    }
}

/// Sets the lines of one song, once.
@MainActor
enum LineSetter {
    struct Set: Equatable {
        var lines: [SetLine]
        var stage: LyricsStage
    }

    static let fontSize = 19.0
    private static var last: (lyrics: SyncedLyrics, width: CGFloat, openSize: OpenSize, set: Set)?

    static func set(_ lyrics: SyncedLyrics, width: CGFloat, openSize: OpenSize) -> Set {
        if let last, last.width == width, last.openSize == openSize, last.lyrics == lyrics { return last.set }
        let font = NSFont.systemFont(ofSize: openSize.scale(fontSize), weight: .bold)
        // Room at the right, so a line that comes into focus does not grow past the edge.
        let lines = lyrics.lines.map { SetLine($0.text, font: font, width: max(40, width - openSize.scale(10))) }
        let set = Set(lines: lines, stage: LyricsStage(heights: lines.map { Double($0.height) }, gap: openSize.scale(11), dots: openSize.scale(18)))
        last = (lyrics, width, openSize, set)
        return set
    }
}
