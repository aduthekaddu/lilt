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
        return Array(tape.lazy.filter { answers.insert($0.answer).inserted }.prefix(count))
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
    /// Some of it came in one piece, pasted, dropped or spoken, and may be someone else's words. It stays so until the line is empty.
    public private(set) var holdsPaste = false

    public init() {}

    /// The line reads `new` now. An input method puts whole words in place of the keys typed for them (`isComposing`).
    public mutating func type(_ new: String, isComposing: Bool = false) {
        let old = text
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        if new.count - start - end > 1, !isComposing { holdsPaste = true }
        text = new
        if new.isEmpty { holdsPaste = false }
    }

    /// Lilt wrote this itself: an example, the end of a word, or a sum from the tape.
    public mutating func put(_ new: String) {
        text = new
        if new.isEmpty { holdsPaste = false }
    }

    public mutating func clear() { put("") }
}

extension LineCommand {
    /// Whether the script says where the typed words go. If not, they go to its end.
    var placesWords: Bool { ["$@", "$*", "$1", "${@", "${*", "${1"].contains(where: script.contains) }

    /// What the shell is given. The words are its arguments, never part of the script.
    public func script(takes words: Bool) -> String {
        words && !placesWords ? script + " \"$@\"" : script
    }

    /// The command and the words as the line shows them.
    func shown(with words: [String]) -> String {
        guard !words.isEmpty else { return script }
        return ([script] + (placesWords ? ["←"] : []) + words.map(Self.quoted)).joined(separator: " ")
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
