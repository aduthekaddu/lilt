import Foundation

/// A sum that makes sense and has no answer.
enum LineFault: Error, Equatable {
    case dividesByZero, tooLarge
    /// The root of a negative number, and the like.
    case hasNoAnswer
    /// Two amounts that cannot be added, such as 5 km + 2 kg.
    case mixes(String, String)
    /// Two currencies. Their rate would have to come from the network.
    case needsRate
}

/// What a line comes to when it is read as a sum.
enum LineSum: Equatable {
    struct Answer: Equatable {
        var number: Decimal
        var unit: LineUnit?
        /// Every number and sign as they were understood.
        var reading: String
        /// Something is still missing at the end, as in "12 ×", and was left out.
        var isPartial = false
        /// A number by itself: nothing to work out.
        var isBare = false
        /// Share of something, written as 12.5%.
        var isShare = false
    }

    case answer(Answer)
    case fault(LineFault, partial: Bool)
    case nothing

    /// Reads `tokens` as a sum. Where a unit's name has two meanings, the one that measures `measuring` counts.
    static func read(_ tokens: ArraySlice<LineToken>, numbers: LineNumbers, last: Decimal? = nil, measuring: LineDimension? = nil) -> LineSum {
        var rest = tokens
        while let end = rest.last, end.mark == "=" || end.mark == "?" { rest.removeLast() }
        guard !rest.isEmpty, rest.count <= 120 else { return .nothing }
        let result = once(rest, numbers, last, measuring)
        if case .answer = result { return result }
        // "1h 30m + 45m" takes m for metres at first. The other units say what is meant.
        for other in rest.compactMap({ $0.typedWord.flatMap { LineUnits.named($0).first?.measures } }) where measuring == nil {
            let second = once(rest, numbers, last, other)
            if case .answer = second { return second }
        }
        return result
    }

    private static func once(_ rest: ArraySlice<LineToken>, _ numbers: LineNumbers, _ last: Decimal?, _ measuring: LineDimension?) -> LineSum {
        // What is still being typed ends too early. What stands before it is already worth showing.
        let dropped = min(4, rest.count)
        for missing in 0..<dropped {
            var reader = SumReader(tokens: rest.dropLast(missing), numbers: numbers, last: last, measuring: measuring)
            do {
                var answer = try reader.read()
                answer.isPartial = missing > 0
                return .answer(answer)
            } catch let fault as LineFault {
                return .fault(fault, partial: missing > 0)
            } catch SumReader.Stop.endsEarly {
                continue
            } catch {
                return .nothing
            }
        }
        return .nothing
    }
}

/// A sum read from left to right, with × before + and a power before both.
private struct SumReader {
    enum Stop: Error { case notASum, endsEarly }

    struct Part {
        var number: Decimal
        var unit: LineUnit?
        var text: String
        /// "15%" itself, or several added up: after + and − it counts from what stands before.
        var isPercent = false
        /// A percentage called a discount, which "on" takes away too.
        var isDiscount = false
        var isBare = false
    }

    /// What a percentage can be called: "15% tip on 80", "500 + 18% GST", "10% discount on 60".
    private static let shareNames = ["tip": "tip", "tax": "tax", "vat": "VAT", "gst": "GST", "service": "service", "fee": "fee", "interest": "interest",
                                     "markup": "markup", "discount": "discount"]

    let tokens: ArraySlice<LineToken>
    let numbers: LineNumbers
    let last: Decimal?
    let measuring: LineDimension?
    private var at: Int
    private var depth = 0

    init(tokens: ArraySlice<LineToken>, numbers: LineNumbers, last: Decimal?, measuring: LineDimension?) {
        self.tokens = tokens
        self.numbers = numbers
        self.last = last
        self.measuring = measuring
        at = tokens.startIndex
    }

    private var next: LineToken? { at < tokens.endIndex ? tokens[at] : nil }
    private var isAtEnd: Bool { at >= tokens.endIndex }

    private mutating func take(_ mark: Character) -> Bool {
        guard next?.mark == mark else { return false }
        at += 1
        return true
    }

    private mutating func take(word: String) -> Bool {
        guard next?.word == word else { return false }
        at += 1
        return true
    }

    mutating func read() throws -> LineSum.Answer {
        if let share = try readShare() { return share }
        let part = try sum()
        guard isAtEnd else { throw Stop.notASum }
        if let unit = part.unit, !Self.isKnown(unit) { throw Stop.notASum }
        if part.isPercent, !part.isBare { return LineSum.Answer(number: part.number * 100, unit: nil, reading: part.text, isShare: true) }
        return LineSum.Answer(number: part.number, unit: part.unit, reading: part.text, isBare: part.isBare && part.unit == nil)
    }

    /// Something per something is only good on the way to an answer, as in $50/h × 8 h.
    private static func isKnown(_ unit: LineUnit) -> Bool {
        unit.measures == .money || LineUnits.named(unit.symbol).contains { $0 == unit } || !unit.symbol.contains { "/·".contains($0) }
    }

    // MARK: Shares

    /// The ways to ask for a percentage: "50 is what % of 200", "what % of 200 is 50", "50 as % of 200", "30 is 20% of what"
    /// and "% change from 50 to 65".
    private mutating func readShare() throws -> LineSum.Answer? {
        let words = tokens.map { $0.word ?? ($0.mark == "%" ? "%" : $0.mark.map(String.init) ?? "#") }
        let percent: Set<String> = ["%", "percent", "percentage"]
        func answer(_ share: Decimal, _ reading: String) throws -> LineSum.Answer {
            LineSum.Answer(number: try checked(share * 100, nil, reading).number, unit: nil, reading: reading, isShare: true)
        }
        func divide(_ part: Part, by whole: Part) throws -> Decimal {
            try Self.checkScales(part, whole)
            guard part.unit?.measures == whole.unit?.measures else { throw Stop.notASum }
            guard whole.number != 0 else { throw LineFault.dividesByZero }
            return (part.number * (part.unit?.factor ?? 1)) / (whole.number * (whole.unit?.factor ?? 1))
        }

        if let change = words.first.map(percent.contains), change, words.count > 1, ["change", "increase", "decrease", "difference"].contains(words[1]) {
            let rest = tokens.dropFirst(words.count > 2 && words[2] == "from" ? 3 : 2)
            guard let to = rest.firstIndex(where: { $0.word == "to" }) else { throw rest.isEmpty ? Stop.notASum : Stop.endsEarly }
            let old = try inner(rest[..<to]), new = try inner(rest[(to + 1)...])
            try Self.checkScales(old, new)
            let gain = Part(number: new.number * (new.unit?.factor ?? 1) - old.number * (old.unit?.factor ?? 1),
                            unit: old.unit.map { LineUnit(symbol: $0.symbol, measures: $0.measures, factor: 1) }, text: "")
            guard new.unit?.measures == old.unit?.measures else { throw Stop.notASum }
            return try answer(divide(gain, by: old), "Change from \(old.text) to \(new.text)")
        }
        // "what % of 200 is 50"
        if words.count > 3, words[0] == "what", percent.contains(words[1]), words[2] == "of", let link = tokens.lastIndex(where: { $0.word == "is" }) {
            let whole = try inner(tokens[(tokens.startIndex + 3)..<link]), part = try inner(tokens[(link + 1)...])
            return try answer(divide(part, by: whole), "\(part.text) of \(whole.text)")
        }
        for link in [["is", "what"], ["as"], ["as", "a"]] {
            guard let start = words.indices.first(where: { $0 > 0 && Array(words[$0...].prefix(link.count)) == link }),
                  words.count > start + link.count + 1, percent.contains(words[start + link.count]), words[start + link.count + 1] == "of" else { continue }
            let part = try inner(tokens[..<(tokens.startIndex + start)])
            let whole = try inner(tokens[(tokens.startIndex + start + link.count + 2)...])
            return try answer(divide(part, by: whole), "\(part.text) of \(whole.text)")
        }
        // "30 is 20% of what"
        if words.count > 4, words.last == "what", words[words.count - 2] == "of", let link = tokens.firstIndex(where: { $0.word == "is" }) {
            let part = try inner(tokens[..<link]), share = try inner(tokens[(link + 1)..<(tokens.endIndex - 2)])
            guard share.isPercent, share.number != 0 else { throw share.number == 0 ? LineFault.dividesByZero : Stop.notASum }
            return LineSum.Answer(number: try checked(part.number / share.number, part.unit, "").number, unit: part.unit, reading: "\(part.text) is \(share.text) of this")
        }
        return nil
    }

    private func inner(_ tokens: ArraySlice<LineToken>) throws -> Part {
        guard !tokens.isEmpty else { throw Stop.endsEarly }
        var reader = SumReader(tokens: tokens, numbers: numbers, last: last, measuring: measuring)
        let part = try reader.sum()
        guard reader.isAtEnd else { throw Stop.notASum }
        return part
    }

    // MARK: Grammar

    private mutating func sum() throws -> Part {
        var left = try product()
        while let sign = next?.mark, sign == "+" || sign == "-" {
            at += 1
            let right = try product()
            let text = "\(left.text) \(sign == "+" ? "+" : "−") \(right.text)"
            if left.isPercent, right.isPercent {
                // 5% + 3% is 8%.
                left = try checked(sign == "+" ? left.number + right.number : left.number - right.number, nil, text)
                left.isPercent = true
            } else if right.isPercent {
                let share = left.number * right.number
                left = try checked(sign == "+" ? left.number + share : left.number - share, left.unit, text)
            } else {
                let amount = try converted(right, to: left)
                left = try checked(sign == "+" ? left.number + amount.number : left.number - amount.number, amount.unit, text)
            }
        }
        return left
    }

    /// Two currencies are not one to one, and the rate is not on this Mac. Two scales of temperature begin at different zeros.
    private static func checkScales(_ one: Part, _ other: Part) throws {
        guard let first = one.unit, let second = other.unit, first != second else { return }
        if let currency = first.currency, let another = second.currency, currency != another { throw LineFault.needsRate }
        if first.measures == .temperature, second.measures == .temperature { throw Stop.notASum }
    }

    /// `part` in the unit of `other`, so that the two can be added.
    private func converted(_ part: Part, to other: Part) throws -> (number: Decimal, unit: LineUnit?) {
        switch (other.unit, part.unit) {
        case (nil, nil): return (part.number, nil)
        case (let unit?, nil), (nil, let unit?):
            // $20 + 5 is $25. For anything else a unit is missing, perhaps because it is still to be typed.
            guard unit.measures == .money else { throw isAtEnd && part.unit == nil ? Stop.endsEarly : Stop.notASum }
            return (part.number, unit)
        case (let old?, let new?):
            guard old.measures == new.measures else { throw LineFault.mixes(old.symbol, new.symbol) }
            if old == new { return (part.number, old) }
            try Self.checkScales(part, other)
            return (part.number * new.factor / old.factor, old)
        }
    }

    private mutating func product() throws -> Part {
        var left = try signed()
        while true {
            if take("*") || (left.unit == nil && next?.word == "x" && take(word: "x")) {
                let right = try signed()
                left = try multiplied(left, right, "\(left.text) × \(right.text)")
            } else if take("/") || take(word: "per") {
                let right = try unit(at: at, measuring: nil) != nil ? oneUnit() : signed()
                left = try divided(left, right, right.text.first?.isNumber == false && right.number == 1 ? "\(left.text)/\(right.text)" : "\(left.text) ÷ \(right.text)")
            } else if take(word: "of") {
                let right = try signed()
                left = try multiplied(left, right, "\(left.text) of \(right.text)")
            } else if left.isPercent, take(word: "off") {
                let right = try signed()
                left = try checked(right.number - right.number * left.number, right.unit, "\(left.text) off \(right.text)")
            } else if left.isPercent, take(word: "on") {
                let right = try signed(), share = right.number * left.number
                left = try checked(left.isDiscount ? right.number - share : right.number + share, right.unit, "\(left.text) on \(right.text)")
            } else if take(word: "mod") || (next?.mark == "%" && take("%")) {
                let right = try signed()
                guard left.unit == nil, right.unit == nil else { throw Stop.notASum }
                guard right.number != 0 else { throw LineFault.dividesByZero }
                let times = (left.number / right.number).roundedDown
                left = try checked(left.number - right.number * times, nil, "\(left.text) mod \(right.text)")
            } else if startsImpliedFactor {
                let right = try power()
                left = try multiplied(left, right, "\(left.text) × \(right.text)")
            } else {
                return left
            }
        }
    }

    /// 2(3 + 4), 2π and (1 + 2)(3 + 4) multiply without a sign. Two numbers in a row do not.
    private var startsImpliedFactor: Bool {
        guard let next else { return false }
        if next.mark == "(" { return true }
        guard let word = next.word else { return next.number != nil && at > tokens.startIndex && tokens[at - 1].mark == ")" }
        return LineFunction(rawValue: word) != nil || Self.constants[word] != nil
    }

    private mutating func signed() throws -> Part {
        var signs = 0
        while next?.mark == "-" || next?.mark == "+" {
            if next?.mark == "-" { signs += 1 }
            at += 1
        }
        let part = try power()
        guard signs > 0 else { return part }
        return Part(number: signs % 2 == 0 ? part.number : -part.number, unit: part.unit, text: String(repeating: "−", count: signs) + part.text,
                    isPercent: part.isPercent, isBare: part.isBare)
    }

    /// Every bracket, power and function inside another goes through here.
    private mutating func power() throws -> Part {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 24 else { throw Stop.notASum }
        let base = try measured()
        guard take("^") else { return base }
        // x² and x³ are written back that way.
        let digit = next?.number
        let isRaised = tokens[at - 1].isAttached && (digit == 2 || digit == 3)
        let exponent = try signed()
        guard base.unit == nil, exponent.unit == nil else { throw Stop.notASum }
        let text = isRaised ? "\(base.text)\(exponent.text == "2" ? "²" : "³")" : "\(base.text)^\(exponent.text)"
        return try checked(Self.raise(base.number, to: exponent.number), nil, text)
    }

    /// A value with what follows it directly: a factorial, a percent sign or a unit.
    private mutating func measured() throws -> Part {
        var part = try value()
        while next?.mark == "!" {
            at += 1
            guard part.unit == nil else { throw Stop.notASum }
            part = try checked(Self.factorial(part.number), nil, "\(part.text)!")
        }
        if part.unit == nil, next?.mark == "%" || ["percent", "pct"].contains(next?.word) {
            // 20 % 3 is a remainder. 20% of 3, 20% + 3 and 20% are not.
            let after = at + 1 < tokens.endIndex ? tokens[at + 1] : nil
            if after?.number != nil || after?.mark == "(", next?.mark == "%" { return part }
            at += 1
            var share = Part(number: part.number / 100, unit: nil, text: "\(part.text)%", isPercent: true, isBare: true)
            if let word = next?.word, let name = Self.shareNames[word] {
                at += 1
                share.text += " \(name)"
                share.isDiscount = word == "discount"
            }
            return share
        }
        return part
    }

    private mutating func value() throws -> Part {
        guard let token = next else { throw Stop.endsEarly }
        at += 1
        switch token.kind {
        case .number(let number):
            return try quantity(number)

        case .mark("("):
            let inside = try sum()
            // The closing bracket may still be on its way.
            guard take(")") || isAtEnd else { throw Stop.notASum }
            return Part(number: inside.number, unit: inside.unit, text: "(\(inside.text))")

        case .mark(let sign):
            // $20 and €3.50
            guard let money = LineUnits.named(String(sign)).first(where: { $0.measures == .money }) else { throw Stop.notASum }
            guard let next else { throw Stop.endsEarly }
            guard let number = next.number else { throw Stop.notASum }
            at += 1
            let amount = try multiplier(of: number)
            return Part(number: amount, unit: money, text: money.write(numbers.show(amount).text))

        case .word:
            let word = token.word!
            if let constant = Self.constants[word] { return Part(number: constant.value, text: constant.text, isBare: word == "e") }
            if ["ans", "answer"].contains(word) {
                guard let last else { throw Stop.notASum }
                return Part(number: last, text: numbers.show(last).text)
            }
            if let function = LineFunction(rawValue: word) { return try apply(function) }
            throw Stop.notASum
        }
    }

    // MARK: Quantities

    private mutating func quantity(_ number: Decimal) throws -> Part {
        let share = takeFraction(after: number), amount = try multiplier(of: share?.value ?? number)
        let text = share.flatMap { $0.value == amount ? $0.text : nil } ?? numbers.show(amount, digits: 15).text
        guard let unit = takeUnit() else { return Part(number: amount, text: text, isBare: true) }
        var whole = Part(number: amount, unit: unit, text: unit.write(text))
        // 5 ft 11 in, 1 h 30 min, 12 lb 4 oz: each smaller than the one before.
        var smallest = unit
        while [.length, .time, .mass].contains(unit.measures) {
            let start = at
            _ = take(word: "and")
            guard let more = next?.number, more >= 0 else { at = start; break }
            at += 1
            // 5'11 and 1h30 leave the last unit out.
            let implied = smallest.symbol == "ft" ? "in" : smallest.symbol == "h" ? "min" : nil
            let isImplied = isAtEnd && implied != nil && more < (implied == "in" ? 12 : 60)
            guard let part = takeUnit(measuring: unit.measures) ?? (isImplied ? LineUnits.named(implied!).first { $0.measures == unit.measures } : nil),
                  part.measures == unit.measures, part.factor < smallest.factor else { at = start; break }
            whole.number += more * part.factor / unit.factor
            whole.text += " " + part.write(numbers.show(more).text)
            smallest = part
        }
        return whole
    }

    /// "3/4 inch", "1/2 million" and "1 1/2 cups": a share, and not a number divided by an amount.
    private mutating func takeFraction(after first: Decimal) -> (value: Decimal, text: String)? {
        /// The two numbers around the "/" at `slash`, with nothing between them.
        func below(_ slash: Int) -> Decimal? {
            guard slash + 1 < tokens.endIndex, tokens[slash].mark == "/", tokens[slash].isAttached, tokens[slash + 1].isAttached,
                  let number = tokens[slash + 1].number, number > 0, number.isWhole else { return nil }
            return number
        }
        guard first.isWhole, first >= 0 else { return nil }
        if let top = next?.number, next?.isAttached == false, top.isWhole, top > 0, let bottom = below(at + 1), top < bottom {
            at += 3
            return (first + top / bottom, "\(numbers.show(first).text) \(numbers.show(top).text)/\(numbers.show(bottom).text)")
        }
        guard let bottom = below(at), at + 2 < tokens.endIndex else { return nil }
        let after = tokens[at + 2]
        let isMultiplied = Self.multipliers[after.word ?? ""] != nil, isShare = after.mark == "%" && first < bottom
        guard isMultiplied || isShare || unit(at: at + 2, measuring: measuring) != nil else { return nil }
        at += 2
        return (first / bottom, "\(numbers.show(first).text)/\(numbers.show(bottom).text)")
    }

    /// 5k, 2.5 million, 3 lakh, 2 dozen.
    private mutating func multiplier(of number: Decimal) throws -> Decimal {
        var amount = number
        while let token = next, let typed = token.typedWord {
            if typed == "k" || typed == "K" {
                // 300 K is a temperature where one is meant.
                if measuring == .temperature || (typed == "K" && !token.isAttached) { break }
                amount *= 1000
            } else if typed == "M", token.isAttached, measuring != .length {
                amount *= 1_000_000
            } else if let times = Self.multipliers[typed.lowercased()] {
                amount *= times
            } else {
                break
            }
            guard !amount.isNaN, abs(amount) < LineNumbers.tenTo(120) else { throw LineFault.tooLarge }
            at += 1
        }
        return amount
    }

    private mutating func takeUnit(measuring dimension: LineDimension? = nil) -> LineUnit? {
        let found = unit(at: at, measuring: dimension ?? measuring)
        guard let found else { return nil }
        at = found.end
        return found.unit
    }

    private mutating func oneUnit() throws -> Part {
        guard let unit = takeUnit() else { throw Stop.notASum }
        return Part(number: 1, unit: unit, text: unit.symbol)
    }

    /// The unit named here, in up to three words, or with a second one after a "/" as in km/h.
    private func unit(at start: Int, measuring dimension: LineDimension?) -> (unit: LineUnit, end: Int)? {
        guard start < tokens.endIndex else { return nil }
        // 50 €, the way much of Europe writes it. In "5 * €20" the sign belongs to what follows.
        if let sign = tokens[start].mark, let money = LineUnits.named(String(sign)).first(where: { $0.measures == .money }) {
            return start + 1 < tokens.endIndex && tokens[start + 1].number != nil ? nil : (money, start + 1)
        }
        guard let first = tokens[start].typedWord, first.lowercased() != "x" else { return nil }
        let choose = { (units: [LineUnit]) in units.first { $0.measures == dimension } ?? units.first }
        let isPer = start + 2 < tokens.endIndex && (tokens[start + 1].mark == "/" || tokens[start + 1].word == "per")
        if isPer, let second = tokens[start + 2].typedWord, let unit = choose(LineUnits.named("\(first)/\(second)")) { return (unit, start + 3) }
        for count in (1...LineUnits.longestName).reversed() where start + count <= tokens.endIndex {
            let words = tokens[start..<(start + count)].compactMap(\.typedWord)
            guard words.count == count, let unit = choose(LineUnits.named(words.joined(separator: " "))) else { continue }
            return (unit, start + count)
        }
        return nil
    }

    // MARK: Arithmetic

    private func checked(_ number: Decimal, _ unit: LineUnit?, _ text: String) throws -> Part {
        guard !number.isNaN, abs(number) < LineNumbers.tenTo(120) else { throw LineFault.tooLarge }
        return Part(number: number, unit: unit, text: text)
    }

    private func multiplied(_ left: Part, _ right: Part, _ text: String) throws -> Part {
        switch (left.unit, right.unit) {
        case (nil, let unit), (let unit, nil):
            return try checked(left.number * right.number, unit, text)
        case (let first?, let second?):
            try Self.checkScales(left, right)
            return try combined(left.number * right.number, first, second, sign: 1, text)
        }
    }

    private func divided(_ left: Part, _ right: Part, _ text: String) throws -> Part {
        guard right.number != 0 else { throw LineFault.dividesByZero }
        switch (left.unit, right.unit) {
        case (let unit, nil): return try checked(left.number / right.number, unit, text)
        case (nil, _?): throw Stop.notASum
        case (let first?, let second?):
            try Self.checkScales(left, right)
            return try combined(left.number / right.number, first, second, sign: -1, text)
        }
    }

    /// Distance over time is a speed, metres times metres an area, and like over like a plain number.
    private func combined(_ number: Decimal, _ first: LineUnit, _ second: LineUnit, sign: Int, _ text: String) throws -> Part {
        guard first.offset == 0, second.offset == 0 else { throw Stop.notASum }
        let measures = first.measures.joined(second.measures, sign: sign)
        let factor = sign > 0 ? first.factor * second.factor : first.factor / second.factor
        if measures.isNothing { return try checked(number * factor, nil, text) }
        if measures == .money {
            // $50/h × 8 h
            guard let currency = first.currency ?? second.currency else { throw Stop.notASum }
            return try checked(number * factor, LineUnit(symbol: String(currency), measures: .money, factor: 1), text)
        }
        if let unit = LineUnits.measuring(measures, factor: factor, like: first) {
            return try checked(number * factor / unit.factor, unit, text)
        }
        return try checked(number, LineUnit(symbol: "\(first.symbol)\(sign > 0 ? "·" : "/")\(second.symbol)", measures: measures, factor: factor), text)
    }

    private static func raise(_ base: Decimal, to exponent: Decimal) throws -> Decimal {
        if base == 0, exponent < 0 { throw LineFault.dividesByZero }
        let size = pow(base.double, exponent.double)
        guard !size.isNaN else { throw LineFault.hasNoAnswer }
        guard abs(size) < 1e120 else { throw LineFault.tooLarge }
        guard abs(exponent) <= 1000, let times = abs(exponent).whole else {
            guard let result = Decimal(approximating: size) else { throw LineFault.tooLarge }
            return result
        }
        if size != 0, abs(size) < 1e-100 { return 0 }
        var result: Decimal = 1, square = base, left = times
        while left > 0 {
            if left % 2 == 1 { result *= square }
            left /= 2
            if left > 0 { square *= square }
        }
        guard !result.isNaN else { throw LineFault.tooLarge }
        return exponent < 0 ? 1 / result : result
    }

    private static func factorial(_ number: Decimal) throws -> Decimal {
        guard number.isWhole, number >= 0 else { throw LineFault.hasNoAnswer }
        guard number <= 80, let count = number.whole else { throw LineFault.tooLarge }
        return (0..<count).reduce(Decimal(1)) { $0 * Decimal($1 + 1) }
    }

    // MARK: Functions

    private mutating func apply(_ function: LineFunction) throws -> Part {
        let name = function.rawValue
        var values: [Part] = []
        if take("(") {
            repeat { values.append(try sum()) } while take(",") || take(";")
            guard take(")") || isAtEnd else { throw Stop.notASum }
        } else {
            values.append(try power())
        }
        // round(2.567, 2) and log(8, 2)
        let second = !function.takesList && values.count == 2 && [.round, .log].contains(function) ? values[1] : nil
        guard function.takesList || values.count == 1 || second != nil, second?.unit == nil else { throw Stop.notASum }
        let first = values[0]
        let text = "\(name)(\(values.map(\.text).joined(separator: numbers.decimal == "," ? "; " : ", ")))"
        if function.takesList {
            // The unit can stand at any of them: sum(10, $5) is $15.
            let measure = values.first { $0.unit != nil } ?? first
            let amounts = try values.map { try converted($0, to: measure).number }
            let total = amounts.reduce(0, +)
            let result: Decimal = switch function {
            case .min: amounts.min()!
            case .max: amounts.max()!
            case .sum: total
            default: total / Decimal(amounts.count)
            }
            return try checked(result, measure.unit, text)
        }
        switch function {
        case .abs: return try checked(abs(first.number), first.unit, text)
        case .round:
            guard let places = (second?.number ?? 0).whole, (0...20).contains(places) else { throw Stop.notASum }
            return try checked(first.number.rounded(places: places), first.unit, text)
        case .floor: return try checked(first.number.roundedDown, first.unit, text)
        case .ceil: return try checked(-(-first.number).roundedDown, first.unit, text)
        default: break
        }
        var input = first.number.double
        let isAngle = [.sin, .cos, .tan].contains(function)
        if let unit = first.unit {
            guard isAngle, unit.measures == .angle else { throw Stop.notASum }
            input = (first.number * unit.factor).double * .pi / 180
        }
        let result: Double = switch function {
        case .sqrt: input.squareRoot()
        case .cbrt: Foundation.cbrt(input)
        case .sin: Foundation.sin(input)
        case .cos: Foundation.cos(input)
        case .tan: Foundation.tan(input)
        case .asin: Foundation.asin(input)
        case .acos: Foundation.acos(input)
        case .atan: Foundation.atan(input)
        case .ln: Foundation.log(input)
        case .log: second.map { Foundation.log(input) / Foundation.log($0.number.double) } ?? Foundation.log10(input)
        case .log2: Foundation.log2(input)
        default: Foundation.exp(input)
        }
        // sin(π) is 0 and tan(90°) has no answer, but a Double comes close to neither.
        guard !result.isNaN, !(isAngle && abs(result) > 1e15) else { throw LineFault.hasNoAnswer }
        guard result.isFinite else { throw result < 0 ? LineFault.hasNoAnswer : LineFault.tooLarge }
        guard let number = Decimal(approximating: isAngle && abs(result) < 1e-15 ? 0 : result) else { throw LineFault.tooLarge }
        let unsure = isAngle && first.unit == nil ? "\(name)(\(first.text) rad)" : text
        return try checked(number, nil, unsure)
    }

    private static let constants: [String: (value: Decimal, text: String)] = [
        "pi": (.pi, "π"), "π": (.pi, "π"), "e": (Decimal(string: "2.7182818284590452353602874713526624977")!, "e"),
        "half": (Decimal(1) / 2, "½"), "quarter": (Decimal(1) / 4, "¼"), "third": (Decimal(1) / 3, "⅓"),
    ]

    private static let multipliers: [String: Decimal] = [
        "hundred": 100, "thousand": 1000, "million": 1_000_000, "mn": 1_000_000, "billion": 1_000_000_000, "bn": 1_000_000_000,
        "trillion": 1_000_000_000_000, "lakh": 100_000, "lakhs": 100_000, "lac": 100_000, "crore": 10_000_000, "crores": 10_000_000,
        "cr": 10_000_000, "dozen": 12,
    ]
}

extension Decimal {
    /// The whole number at or below this.
    var roundedDown: Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, 0, .down)
        return result
    }
}
