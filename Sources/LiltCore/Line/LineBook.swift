import Foundation

/// What the quick line keeps: the user's snippets and commands, and the tape of recent answers.
public struct LineBook: Equatable, Sendable, Codable {
    /// A sum and what it came to.
    public struct Entry: Equatable, Sendable, Codable {
        public var line: String
        public var answer: String
        /// What Return copied.
        public var copied: String

        public init(line: String, answer: String, copied: String) {
            self.line = line
            self.answer = answer
            self.copied = copied
        }
    }

    public static let maximumTape = 50
    public static let maximumNameLength = 40

    public var snippets: [LineSnippet]
    public var commands: [LineCommand]
    /// Newest first.
    public private(set) var tape: [Entry]

    public init(snippets: [LineSnippet] = [], commands: [LineCommand] = [], tape: [Entry] = []) {
        self.snippets = snippets
        self.commands = commands
        self.tape = Array(tape.prefix(Self.maximumTape))
    }

    /// A book from before one of the lists was in it still opens.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(snippets: try values.decodeIfPresent([LineSnippet].self, forKey: .snippets) ?? [],
                  commands: try values.decodeIfPresent([LineCommand].self, forKey: .commands) ?? [],
                  tape: try values.decodeIfPresent([Entry].self, forKey: .tape) ?? [])
    }

    /// Keeps a snippet in place of the one with its name, which comes back.
    @discardableResult
    public mutating func keep(_ snippet: LineSnippet) -> LineSnippet? {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else {
            snippets.append(snippet)
            return nil
        }
        defer { snippets[index] = snippet }
        return snippets[index]
    }

    /// The same sum again moves up instead of standing there twice.
    public mutating func remember(_ entry: Entry) {
        tape.removeAll { $0.line == entry.line }
        tape.insert(entry, at: 0)
        tape = Array(tape.prefix(Self.maximumTape))
    }

    public mutating func clearTape() { tape = [] }

    /// The newest answers. Two sums can come to the same, which is then there once.
    public func recent(_ count: Int) -> [Entry] {
        var answers = Set<String>()
        return Array(tape.filter { answers.insert($0.answer).inserted }.prefix(count))
    }

    /// The number that "ans" stands for: the newest answer that is one.
    public func lastAnswer(_ numbers: LineNumbers) -> Decimal? {
        tape.lazy.compactMap { entry in
            let digits = entry.copied.replacing(String(numbers.decimal), with: ".")
            guard digits.contains(where: \.isDigit), digits.allSatisfy({ $0.isDigit || "-.e".contains($0) }) else { return nil }
            return Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX"))
        }.first
    }
}

/// The text on the line, and whether all of it was typed.
public struct LineTyping: Equatable, Sendable {
    public private(set) var text = ""
    /// Some of it came in one piece, pasted or dropped, and may be someone else's words. It stays so until none of it is left.
    public private(set) var holdsPaste = false

    public init() {}

    /// The line reads `new` now. An input method puts whole words in place of the keys typed for them (`isComposing`).
    public mutating func type(_ new: String, isComposing: Bool = false, isPasted: Bool = false) {
        let old = text
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        if start + end == 0 { holdsPaste = false }
        if isPasted || (new.count - start - end > 1 && !isComposing) { holdsPaste = true }
        text = new
        if new.isEmpty { holdsPaste = false }
    }

    /// Lilt wrote this itself: an example or the end of a word. With `isForeign` the words are not the user's, such as the
    /// name of an app, or can have been pasted once, as a line on the tape.
    public mutating func put(_ new: String, isForeign: Bool = false) {
        text = new
        if isForeign { holdsPaste = true }
        if new.isEmpty { holdsPaste = false }
    }

    public mutating func clear() { put("") }
}

extension LineCommand {
    /// What a script says about the typed words, read the way a shell reads it.
    private struct Shape {
        /// It says where they go: "$@", "$1" or "${1:-x}".
        var placesWords = false
        /// It does not work without one: "$1".
        var needsWords = false
        /// Words after the end would not reach the last command: they would be lost in a comment, or run as a command.
        var isClosed = false
    }

    /// The command that the shell is reading. "LANG=C" and "> log" name no program, so the next word would become one.
    private struct Simple {
        private(set) var namesProgram = false
        private var word = ""
        private var isTarget = false

        mutating func add(_ mark: Character) { word.append(mark) }

        mutating func endWord() {
            defer { word = "" }
            guard !word.isEmpty else { return }
            if isTarget { return isTarget = false }
            if ["{", "then", "do", "else", "!", "time", "coproc", "noglob", "nocorrect"].contains(word) { return }
            if let target = word.wholeMatch(of: /[0-9]*(?:&>>?|>>?[&|]?|<[>&]?)(.*)/)?.1 { return isTarget = target.isEmpty }
            if word.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\+?=/) == nil { namesProgram = true }
        }
    }

    private var shape: Shape {
        let script = Array(script.trimmingCharacters(in: .whitespacesAndNewlines))
        var shape = Shape(), simple = Simple(), quote: Character?, isEscaped = false, before: Character = " "
        for (index, mark) in script.enumerated() {
            defer { before = mark }
            guard !isEscaped else { simple.add(mark); isEscaped = false; continue }
            // ">&", "&>" and ">|" are one mark, and name a file.
            let isArrow = mark == "&" && script[(index + 1)...].first == ">" || "&|".contains(mark) && "<>".contains(before)
            if quote == nil, mark.isNewline || ";&|()".contains(mark), !isArrow {
                simple = Simple()
            } else if quote == nil, mark.isWhitespace {
                simple.endWord()
            } else {
                simple.add(mark)
            }
            switch mark {
            case "\\" where quote != "'": isEscaped = true
            case "'" where quote != "\"", "\"" where quote != "'": quote = quote == nil ? mark : nil
            // A command or a choice inside the script has words and quotes of its own, and they are not read here.
            case "`" where quote != "'": shape.isClosed = true
            case "$" where quote != "'":
                let rest = script[(index + 1)...].prefix(3), name = rest.first == "{" ? rest.dropFirst() : rest
                if rest.first == "(" { shape.isClosed = true }
                if rest.first == "{", script[(index + 2)...].first(where: { !$0.isLetter && !$0.isNumber && $0 != "_" }) != "}" { shape.isClosed = true }
                guard let word = name.first, "@*123456789".contains(word) else { continue }
                shape.placesWords = true
                if word.isNumber, rest.first != "{" || name.dropFirst().first == "}" { shape.needsWords = true }
            case "#" where quote == nil && before.isWhitespace: shape.isClosed = true
            case "<" where quote == nil && before == "<": shape.isClosed = true
            default: break
            }
        }
        simple.endWord()
        if !simple.namesProgram { shape.isClosed = true }
        let last = script.split(whereSeparator: \.isWhitespace).last.map { String($0) } ?? ""
        let openEnds = [";", "&", "|", "(", ")", "{", "}", "\\", ">", "<"]
        if script.contains(where: \.isNewline) || openEnds.contains(where: { last.hasSuffix($0) }) || ["fi", "done", "esac", "then", "do", "else"].contains(last) {
            shape.isClosed = true
        }
        return shape
    }

    /// Whether words can be typed after the name.
    public var takesWords: Bool { shape.placesWords || !shape.isClosed }
    var needsWords: Bool { shape.needsWords }

    /// What the shell is given. The words are its arguments, never part of the script. Without a place of their own they
    /// go to the end.
    public func script(takes words: Bool) -> String {
        let script = script.trimmingCharacters(in: .whitespacesAndNewlines)
        return words && !shape.placesWords ? script + " \"$@\"" : script
    }

    /// The command and the words as the line shows them. A script of many lines keeps its line breaks in sight.
    func shown(with words: [String]) -> String {
        let lines = script.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        let script = lines.count > 1000 ? String(lines.prefix(1000)) + "…" : lines
        guard !words.isEmpty else { return script }
        return ([script] + (shape.placesWords ? ["←"] : []) + words.map(Self.quoted)).joined(separator: " ")
    }

    /// What was typed as a script, without the curly quotes and long dashes that a Mac can put in place of the typed ones.
    /// A shell knows only the plain marks.
    public static func plain(_ script: String) -> String {
        let marks: [Character: String] = ["“": "\"", "”": "\"", "„": "\"", "‘": "'", "’": "'", "—": "--", "–": "-"]
        return script.reduce(into: "") { $0 += marks[$1] ?? String($1) }
    }

    /// A word as the shell will take it.
    static func quoted(_ word: String) -> String {
        word.allSatisfy { $0.isLetter || $0.isNumber || "-_./:=@+,".contains($0) } ? word : "'\(word.replacing("'", with: "'\\''"))'"
    }
}
