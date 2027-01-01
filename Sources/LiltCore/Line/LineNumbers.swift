import Foundation

/// How numbers are written in one place: 1,234.5 or 1.234,5 or 12,34,567.
public struct LineNumbers: Equatable, Sendable {
    public var decimal: Character
    public var grouping: Character
    /// The digits in every group but the last: 3 in most places, 2 in India.
    public var groupSize: Int

    public init(decimal: Character = ".", grouping: Character = ",", groupSize: Int = 3) {
        self.decimal = decimal
        self.grouping = grouping
        self.groupSize = groupSize
    }

    public init(locale: Locale) {
        let format = NumberFormatter()
        format.locale = locale
        format.numberStyle = .decimal
        self.init(decimal: format.decimalSeparator.first ?? ".",
                  grouping: format.groupingSeparator.first ?? ",",
                  groupSize: format.secondaryGroupingSize > 0 ? format.secondaryGroupingSize : 3)
    }

    // MARK: Reading

    /// The number that starts at `start`, however it is written: 1234.5, 1,234.5, 1.234,5, 1,00,000, 12'345, 1_000, .5, 1e9.
    /// Nil where none starts there, and for what only looks like one, such as 1.2.3.
    /// With `commaSeparates`, a comma stands between two numbers, as in max(1,2).
    func read(_ text: [Character], at start: Int, commaSeparates: Bool = false) -> (value: Decimal, end: Int)? {
        guard start < text.count else { return nil }
        if let based = readBased(text, at: start) { return based }
        var run: [Character] = [], end = start
        while end < text.count {
            if text[end].isDigit { run.append(text[end]); end += 1; continue }
            guard let mark = separator(text, at: end), !(commaSeparates && mark == ",") else { break }
            if run.isEmpty, mark != "." { break }
            run.append(mark)
            end += 1
        }
        // "5." may be on its way to 5.2.
        if end < text.count, text[end] == ".", end + 1 == text.count || " )+-*/×÷−%^".contains(text[end + 1]) { end += 1 }
        guard run.contains(where: \.isDigit), let digits = plainDigits(run, isLast: end == text.count),
              var value = Decimal(string: digits, locale: Self.posix) else { return nil }
        if let power = readPower(text, at: end) {
            value *= Self.tenTo(power.value)
            end = power.end
        }
        return value.isNaN ? nil : (value, end)
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    static func tenTo(_ power: Int) -> Decimal { Decimal(sign: .plus, exponent: power, significand: 1) }

    /// A mark inside a number, which a digit has to follow. Every mark that only groups digits comes back as "_".
    private func separator(_ text: [Character], at index: Int) -> Character? {
        guard index + 1 < text.count, text[index + 1].isDigit else { return nil }
        switch text[index] {
        case ".", ",": return text[index]
        case "_": return "_"
        case "'", "’", "\u{A0}", "\u{202F}", "\u{2009}": return threeDigits(text, after: index) ? "_" : nil
        case " " where grouping.isWhitespace && index > 0 && text[index - 1].isDigit: return threeDigits(text, after: index) ? "_" : nil
        default: return nil
        }
    }

    private func threeDigits(_ text: [Character], after index: Int) -> Bool {
        let next = text[(index + 1)...].prefix(4)
        return next.count >= 3 && next.prefix(3).allSatisfy(\.isDigit) && !(next.count == 4 && next.last!.isDigit)
    }

    /// The digits with "." before the fraction and no groups. Nil if the marks do not make sense.
    private func plainDigits(_ run: [Character], isLast: Bool) -> String? {
        let points = run.count(where: { $0 == "." }), commas = run.count(where: { $0 == "," })
        let hasMarks = run.contains("_")
        let fraction: Character?
        switch (points, commas) {
        case (0, 0):
            fraction = nil
        case (1..., 1...):
            // Both are there, so the last one starts the fraction, and there is one of it.
            let last = run.last { $0 == "." || $0 == "," }!
            guard (last == "." ? points : commas) == 1 else { return nil }
            fraction = last
        case (1, 0), (0, 1):
            fraction = startsFraction(points == 1 ? "." : ",", in: run, hasMarks: hasMarks) ? (points == 1 ? "." : ",") : nil
        default:
            guard !hasMarks else { return nil }
            fraction = nil
        }
        let parts = run.split(separator: fraction ?? "\0", maxSplits: 1, omittingEmptySubsequences: false)
        let groups = parts[0].split(omittingEmptySubsequences: false) { !$0.isDigit }.map(\.count)
        guard isGrouped(groups, by: parts[0].first { !$0.isDigit }, isLast: isLast && fraction == nil) else { return nil }
        let whole = String(parts[0].filter(\.isDigit))
        guard parts.count == 2 else { return whole }
        return "\(whole.isEmpty ? "0" : whole).\(String(parts[1].filter(\.isDigit)))"
    }

    /// Whether the only "." or "," of a number starts its fraction. 1,234 can be read both ways, and then this place decides.
    private func startsFraction(_ mark: Character, in run: [Character], hasMarks: Bool) -> Bool {
        let whole = run.prefix { $0 != mark }, rest = run.dropFirst(whole.count + 1)
        guard !hasMarks, rest.count == 3, (1...3).contains(whole.count), whole.first != "0" else { return true }
        if mark == decimal { return true }
        return mark != grouping && decimal != (mark == "." ? "," : ".")
    }

    /// Whether groups of these lengths are how anyone writes a number. The last group may still be on its way.
    private func isGrouped(_ groups: [Int], by mark: Character?, isLast: Bool) -> Bool {
        guard groups.count > 1 else { return true }
        // An underscore can stand anywhere, as in code.
        if mark == "_" { return groups.allSatisfy { $0 > 0 } }
        let middle = groups.dropFirst().dropLast(), last = groups.last!
        guard last == 3 || (isLast && mark == grouping && (1...3).contains(last)) else { return false }
        return (1...3).contains(groups[0]) && (middle.allSatisfy { $0 == 3 } || (groups[0] <= 2 && middle.allSatisfy { $0 == 2 }))
    }

    /// e9, e-3 or E+5, right after a number.
    private func readPower(_ text: [Character], at start: Int) -> (value: Int, end: Int)? {
        guard start < text.count, text[start] == "e" || text[start] == "E" else { return nil }
        var end = start + 1, sign = 1
        if end < text.count, "+-−".contains(text[end]) {
            if text[end] != "+" { sign = -1 }
            end += 1
        }
        let digits = text[end...].prefix(while: \.isDigit)
        guard (1...3).contains(digits.count), let power = Int(String(digits)), power <= 100 else { return nil }
        end += digits.count
        if end < text.count, text[end].isLetter { return nil }
        return (sign * power, end)
    }

    /// 0xff, 0b1010 and 0o17.
    private func readBased(_ text: [Character], at start: Int) -> (value: Decimal, end: Int)? {
        guard text[start] == "0", start + 2 < text.count else { return nil }
        let radix: Int
        switch text[start + 1] {
        case "x", "X": radix = 16
        case "b", "B": radix = 2
        case "o", "O": radix = 8
        default: return nil
        }
        let digits = text[(start + 2)...].prefix { $0 == "_" || Int(String($0), radix: radix) != nil }
        let end = start + 2 + digits.count
        guard let value = UInt64(String(digits.filter { $0 != "_" }), radix: radix),
              end == text.count || !(text[end].isLetter || text[end].isDigit) else { return nil }
        return (Decimal(value), end)
    }

    // MARK: Writing

    /// A number as the line shows it, and as it is copied: the same digits, without groups.
    struct Shown: Equatable {
        var text: String
        var plain: String
    }

    /// Exact where the number has no more than `exact` digits, or is whole. Any other is cut to `digits` digits.
    func show(_ value: Decimal, exact longest: Int = 15, digits: Int = 10) -> Shown {
        let exact = value.plainText
        let size = Self.significantDigits(exact)
        let isWhole = !exact.contains(".")
        if size <= longest || (isWhole && exact.count <= 22), Self.magnitude(value) < 21, Self.magnitude(value) > -10 || value == 0 {
            return written(exact)
        }
        let magnitude = Self.magnitude(value)
        if (-7..<15).contains(magnitude) {
            return written(value.rounded(places: max(0, max(digits, magnitude + 1) - 1 - magnitude)).plainText)
        }
        let text = written((value / Self.tenTo(magnitude)).rounded(places: digits - 1).plainText)
        return Shown(text: "\(text.text) × 10\(Self.raised(magnitude))", plain: "\(text.plain)e\(magnitude)")
    }

    /// Money: two places, or none for a whole amount. A few cents and less keep the digits that count.
    func showMoney(_ value: Decimal) -> Shown {
        let rounded = value.rounded(places: 2)
        if rounded != value, abs(value) < Decimal(1) / 10 { return show(value, exact: 4, digits: 3) }
        var digits = rounded.plainText
        if let point = digits.firstIndex(of: "."), digits.distance(from: point, to: digits.endIndex) == 2 { digits += "0" }
        return written(digits)
    }

    private func written(_ digits: String) -> Shown {
        let isNegative = digits.hasPrefix("-")
        let parts = digits.drop { $0 == "-" }.split(separator: ".")
        let whole = Array(parts[0])
        var groups: [String] = []
        var end = whole.count, size = 3
        while end > 0 {
            groups.insert(String(whole[max(0, end - size)..<end]), at: 0)
            end -= size
            size = groupSize
        }
        let fraction = parts.count == 2 ? "\(decimal)\(parts[1])" : ""
        let mark = grouping == " " ? "\u{A0}" : String(grouping)
        return Shown(text: (isNegative ? "−" : "") + groups.joined(separator: mark) + fraction,
                     plain: (isNegative ? "-" : "") + String(whole) + fraction)
    }

    private static func raised(_ power: Int) -> String {
        let small = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        return (power < 0 ? "⁻" : "") + String(String(abs(power)).compactMap { $0.wholeNumberValue.map { small[$0] } })
    }

    private static func significantDigits(_ digits: String) -> Int {
        let digits = digits.filter(\.isDigit).drop { $0 == "0" }
        return digits.reversed().drop { $0 == "0" }.count
    }

    /// The power of ten of the first digit: 2 for 640, -3 for 0.0042.
    private static func magnitude(_ value: Decimal) -> Int {
        let digits = value.plainText.drop { $0 == "-" }
        let whole = digits.prefix { $0 != "." }
        if whole != "0" { return whole.count - 1 }
        let fraction = digits.dropFirst(2)
        return fraction.isEmpty ? 0 : -(fraction.prefix { $0 == "0" }.count + 1)
    }
}

extension Character {
    /// 0 to 9 and no other script or style of digit, so that ² is never read as 2.
    var isDigit: Bool { isASCII && isNumber }
}

extension Decimal {
    /// Every digit, with "." before the fraction.
    var plainText: String {
        var value = self
        return NSDecimalString(&value, Locale(identifier: "en_US_POSIX"))
    }

    func rounded(places: Int) -> Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, places, .plain)
        return result
    }

    /// All 17 digits a Double can hold, so that one that does not end is seen to be cut. Nil for what is not a number.
    init?(approximating value: Double) {
        guard value.isFinite else { return nil }
        guard value != 0 else { self = 0; return }
        let power = Int(log10(abs(value)).rounded(.down)) - 16
        guard (-120...100).contains(power) else { return nil }
        // Dividing by a whole power of ten is exact where multiplying by a fraction is not.
        let digits = (power < 0 ? value * pow(10, Double(-power)) : value / pow(10, Double(power))).rounded()
        self = Decimal(Int64(digits)) * LineNumbers.tenTo(power)
    }

    var double: Double { NSDecimalNumber(decimal: self).doubleValue }
    var isWhole: Bool { rounded(places: 0) == self }
    /// Nil for what is no whole number, or too large for one. NSDecimalNumber's intValue is another number altogether
    /// for a 5 that came out of a division, with its long row of zeros.
    var whole: Int? { isWhole ? Int(rounded(places: 0).plainText) : nil }
}
