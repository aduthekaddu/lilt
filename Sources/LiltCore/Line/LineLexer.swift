import Foundation

/// The pieces of a typed line: numbers, words, and single marks.
struct LineToken: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case number(Decimal)
        /// As typed. Compare with `word`, which ignores capitals.
        case word(String)
        case mark(Character)
    }

    var kind: Kind
    /// Nothing stands between this and the piece before it.
    var isAttached: Bool

    var word: String? { if case .word(let word) = kind { word.lowercased() } else { nil } }
    var typedWord: String? { if case .word(let word) = kind { word } else { nil } }
    var number: Decimal? { if case .number(let number) = kind { number } else { nil } }
    var mark: Character? { if case .mark(let mark) = kind { mark } else { nil } }
}

enum LineLexer {
    /// Longer than any sum someone types; a pasted page is not one.
    static let longestLine = 400

    static func tokens(_ line: String, numbers: LineNumbers) -> [LineToken]? {
        guard line.count <= longestLine else { return nil }
        let text = Array(line)
        var tokens: [LineToken] = [], at = 0, isAttached = false
        /// What each open bracket belongs to.
        var brackets: [LineFunction?] = []

        func add(_ kind: LineToken.Kind) { tokens.append(LineToken(kind: kind, isAttached: isAttached && !tokens.isEmpty)) }

        while at < text.count {
            let character = text[at]
            if character.isWhitespace || character == "\u{200B}" { isAttached = false; at += 1; continue }
            if let number = number(text, at: at, in: brackets.last ?? nil, numbers) {
                add(.number(number.value))
                at = number.end
            } else if let part = fractions[character] {
                // 1½ is one and a half.
                if isAttached, let whole = tokens.last?.number {
                    tokens[tokens.count - 1].kind = .number(whole + part)
                } else {
                    add(.number(part))
                }
                at += 1
            } else if character.isLetter || character == "°" || character == "µ" {
                var end = at + 1
                while end < text.count, text[end].isLetter { end += 1 }
                var word = String(text[at..<end])
                // m2, ft³ and km^2 are units of their own. 5ft2 is a height, and 100ft2 is not.
                let feet = tokens.last?.number ?? 0
                let isHeight = word.lowercased() == "ft" && isAttached && feet.isWhole && feet >= 1 && feet <= 8
                if let power = power(text, at: end), !(isHeight && end < text.count && text[end].isDigit), !LineUnits.named("\(word)\(power.digit)").isEmpty {
                    word += String(power.digit)
                    end = power.end
                }
                // log2 and log10 have a number in their name. log 2 and log25 do not.
                for base in ["2", "10"] where word.lowercased() == "log" && String(text[end...].prefix(base.count)) == base {
                    let after = end + base.count
                    guard after < text.count, text[after] == " " || text[after] == "(" else { continue }
                    if base == "2" { word = "log2" }
                    end = after
                }
                add(.word(word))
                at = end
            } else if let word = feetAndInches[character], let last = tokens.last, last.number != nil, isAttached {
                // 5'11"
                let isDouble = word == "ft" && at + 1 < text.count && text[at + 1] == character
                add(.word(isDouble ? "in" : word))
                at += isDouble ? 2 : 1
            } else {
                let next = at + 1 < text.count ? text[at + 1] : nil
                switch (character, next) {
                case ("*", "*"): add(.mark("^")); at += 1
                case ("-", ">"), ("=", ">"): add(.word("to")); at += 1
                case ("→", _): add(.word("to"))
                case ("×", _), ("✕", _), ("∙", _), ("⋅", _), ("·", _): add(.mark("*"))
                case ("÷", _), ("∕", _): add(.mark("/"))
                case ("−", _), ("–", _), ("—", _): add(.mark("-"))
                case ("√", _): add(.word("sqrt"))
                case ("²", _): add(.mark("^")); isAttached = true; add(.number(2))
                case ("³", _): add(.mark("^")); isAttached = true; add(.number(3))
                case ("[", _): add(.mark("("))
                case ("]", _): add(.mark(")"))
                default: add(.mark(character))
                }
                if tokens.last?.mark == "(" {
                    let name = tokens.dropLast().last?.word ?? ""
                    brackets.append(LineFunction(rawValue: name) ?? (brackets.last ?? nil))
                } else if tokens.last?.mark == ")" {
                    _ = brackets.popLast()
                }
                at += 1
            }
            isAttached = true
        }
        return tokens
    }

    /// The number at `at`. In max(1,234) the comma parts two numbers, and in round(2.567,2) too, but not in sqrt(1,234).
    private static func number(_ text: [Character], at: Int, in function: LineFunction?, _ numbers: LineNumbers) -> (value: Decimal, end: Int)? {
        guard let function, numbers.decimal != "," else { return numbers.read(text, at: at) }
        if function.takesList { return numbers.read(text, at: at, commaSeparates: true) }
        guard let number = numbers.read(text, at: at) else { return numbers.read(text, at: at, commaSeparates: true) }
        let marks = text[at..<number.end]
        guard let comma = marks.lastIndex(of: ",") else { return number }
        // It groups digits where three of them follow, up to the point or the end.
        let isGroup = marks[(comma + 1)...].prefix(while: \.isDigit).count == 3 && !marks[..<comma].contains(".")
        return isGroup ? number : numbers.read(text, at: at, commaSeparates: true)
    }

    private static let fractions: [Character: Decimal] = [
        "½": Decimal(1) / 2, "¼": Decimal(1) / 4, "¾": Decimal(3) / 4, "⅓": Decimal(1) / 3, "⅔": Decimal(2) / 3, "⅛": Decimal(1) / 8,
        "⅜": Decimal(3) / 8, "⅝": Decimal(5) / 8, "⅞": Decimal(7) / 8, "⅕": Decimal(1) / 5, "⅙": Decimal(1) / 6,
    ]

    private static let feetAndInches: [Character: String] = ["'": "ft", "’": "ft", "′": "ft", "\"": "in", "”": "in", "″": "in"]

    /// A 2 or a 3 after a unit's name, and nothing that makes it a longer number.
    private static func power(_ text: [Character], at index: Int) -> (digit: Character, end: Int)? {
        guard index < text.count else { return nil }
        if text[index] == "²" { return ("2", index + 1) }
        if text[index] == "³" { return ("3", index + 1) }
        let digit = text[index] == "^" ? index + 1 : index
        guard digit < text.count, text[digit] == "2" || text[digit] == "3" else { return nil }
        if digit + 1 < text.count, text[digit + 1].isDigit || ".,".contains(text[digit + 1]) || text[digit + 1].isLetter { return nil }
        return (text[digit], digit + 1)
    }
}

/// The functions a sum can use.
enum LineFunction: String, CaseIterable {
    case sqrt, cbrt, abs, round, floor, ceil, sin, cos, tan, asin, acos, atan, ln, log, log2, exp, min, max, avg, average, mean, sum

    /// Whether commas between its brackets part one number from the next.
    static func takesList(_ word: String) -> Bool {
        switch LineFunction(rawValue: word) {
        case .min, .max, .avg, .average, .mean, .sum: true
        default: false
        }
    }

    var takesList: Bool { Self.takesList(rawValue) }
}
