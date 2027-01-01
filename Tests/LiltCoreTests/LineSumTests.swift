import Foundation
import Testing
@testable import LiltCore

/// What a line comes to when it is a sum, an amount or a number, in the words the island shows.
@Suite struct LineSumTests {
    static let point = LineNumbers()
    static let comma = LineNumbers(decimal: ",", grouping: ".")
    static let india = LineNumbers(groupSize: 2)
    static let swiss = LineNumbers(decimal: ".", grouping: "’")
    static let french = LineNumbers(decimal: ",", grouping: "\u{202F}")

    private func first(_ line: String, _ numbers: LineNumbers = point, last: Decimal? = nil) -> LineReading? {
        LineReader.read(line, in: context(numbers, last: last)).first { [.sum, .unit].contains($0.kind) }
    }

    private func context(_ numbers: LineNumbers = point, last: Decimal? = nil) -> LineContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return LineContext(now: Date(timeIntervalSince1970: 1_800_000_000), calendar: calendar, numbers: numbers, lastAnswer: last)
    }

    @Test("Plain sums, in the usual order", arguments: [
        ("1+1", "2"), ("2 + 3 * 4", "14"), ("(2 + 3) * 4", "20"), ("10 - 4 - 3", "3"), ("100 / 8", "12.5"), ("2 ^ 10", "1,024"), ("2 ** 3 ** 2", "512"),
        ("-3^2", "−9"), ("(-3)^2", "9"), ("2^-2", "0.25"), ("5 - -3", "8"), ("5 × 6 ÷ 3 − 1", "9"), ("0.1 + 0.2", "0.3"), ("1/3", "0.3333333333"),
        ("1/3*3", "1"), ("22/7", "3.142857143"), ("3(4 + 1)", "15"), ("(1+2)(3+4)", "21"), ("2pi", "6.283185307"), ("1920x1080", "2,073,600"),
        ("12 x 4", "48"), ("5!", "120"), ("17 mod 5", "2"), ("17 % 5", "2"), ("-7 mod 3", "2"), ("sqrt 144", "12"), ("√2", "1.414213562"),
        ("sqrt(3^2 + 4^2)", "5"), ("cbrt(27)", "3"), ("abs(-4)", "4"), ("round(2.5)", "3"), ("floor(-2.5)", "−3"), ("ceil(2.1)", "3"),
        ("log(1000)", "3"), ("ln(e)", "1"), ("log2 1024", "10"), ("log10(100)", "2"), ("log 100", "2"), ("log100", "2"), ("sin(30°)", "0.5"), ("sin(30 deg)", "0.5"), ("cos(0)", "1"), ("sin(pi)", "0"),
        ("min(4, 2, 9)", "2"), ("max(1,2)", "2"), ("avg(2, 4, 9)", "5"), ("sum(1,2,3)", "6"), ("max(1,234)", "234"),
        ("5k + 500", "5,500"), ("2.5M / 2", "1,250,000"), ("3 lakh + 50 thousand", "350,000"), ("1.5 crore / 3", "5,000,000"), ("2 dozen + 1", "25"),
        ("half of 90", "45"), ("2/3 of 90", "60"), ("1½ + ¼", "1.75"), ("5² + 2³", "33"), ("1e3 + 1", "1,001"), ("1.5e-3 * 2", "0.003"),
        ("0xff", "255"), ("0xFF + 1", "256"), ("0b1010 * 2", "20"), ("0o17 + 0", "15"), ("1_000 * 2", "2,000"),
        ("what is 5 + 3?", "8"), ("calc 7*6", "42"), ("= 9 - 4", "5"), ("12*4=", "48"), ("sum(1,2,3", "6"), ("(2 + 3", "5"),
        ("2^64", "18,446,744,073,709,551,616"), ("2^100", "1.2676506 × 10³⁰"), ("1/8192", "0.0001220703125"), ("1e-12 / 3", "3.333333333 × 10⁻¹³"),
        ("999999999999999 + 1", "1,000,000,000,000,000"), ("0^0", "1"), ("20!", "2,432,902,008,176,640,000"), ("5 - 5", "0"), ("-5 + 5", "0"),
        ("round(2.567, 2)", "2.57"), ("round(2.567,2)", "2.57"), ("log(8,2)", "3"), ("log(1000, 10)", "3"), ("sqrt(1,234,321)", "1,111"), ("round(1,234.5)", "1,235"),
        ("1 1/2 + 2", "3.5"), ("3/8 in decimal", "0.375"), ("25% in decimal", "0.25"), ("1/2 million + 1", "500,001"), ("1/2% of 200", "1"),
        ("(50/5/2)!", "120"), ("2^(50/5/2)", "32"), ("round(2.567, 4/2)", "2.57"), ("510/2 in hex", "0xFF"), ("25/5 dozen + 1", "61"),
    ])
    func sums(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
        #expect(first(line)?.state == .ready)
    }

    @Test("A percentage counts from what stands before it after + and −, and adds up with another", arguments: [
        ("18% of 240", "43.2"), ("200 + 10%", "220"), ("200 - 10%", "180"), ("200 + 10% + 10%", "242"), ("200 * 10%", "20"), ("200 / 10%", "2,000"),
        ("20% off 50", "40"), ("20% on 50", "60"), ("15% of 640 + 20", "116"), ("100 + 5% * 2", "100.1"), ("50% + 50%", "100%"), ("100% - 15% - 5%", "80%"), ("(5% + 3%) of 200", "16"), ("5% + 3% in decimal", "0.08"), ("5% + 3% as %", "8%"),
        ("18 percent of 240", "43.2"), ("50 is what % of 200", "25%"), ("what % of 200 is 50", "25%"), ("50 as % of 200", "25%"), ("50 as a % of 200", "25%"),
        ("30 is 20% of what", "150"), ("% change from 50 to 65", "30%"), ("percent change 80 to 60", "−25%"), ("0.25 as %", "25%"), ("1/8 in percent", "12.5%"),
        ("(10%) + 5", "5.1"), ("-10% of 50", "−5"),
        ("15% tip on 80", "92"), ("18% gst on 500", "590"), ("500 + 18% GST", "590"), ("10% discount on 60", "54"), ("15% tax of 80", "12"), ("60 - 10% discount", "54"),
    ])
    func percentages(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
    }

    @Test("Money keeps its sign and two places", arguments: [
        ("20% off $50", "$40"), ("$19.99 * 3", "$59.97"), ("$10 / 3", "$3.33"), ("$20 + 5", "$25"), ("€1,299 - 15%", "€1,104.15"), ("$100 / $20", "5"),
        ("₹500 + 18%", "₹590"), ("50 usd + 5 usd", "$55"), ("$5k * 12", "$60,000"), ("$50/h * 8 h", "$400"), ("$50 per hour * 90 min", "$75"),
        ("€30/h * 2h", "€60"), ("sum(10, $5)", "$15"), ("($2 * $3 * $4) / ($2 * $3)", "$4"), ("$6 / (3 km / $2) * 3 km / $4", "$3"), ("max(2, $5, 3)", "$5"), ("$5 - $8", "−$3"), ("$2.5 + 0", "$2.50"),
        ("$3 / 1000", "$0.003"), ("$0.0125 * 1", "$0.0125"), ("$1 / 30", "$0.0333"), ("50 € + 20%", "€60"), ("100€ - 15%", "€85"), ("50 €/h * 8 h", "€400"),
    ])
    func money(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
    }

    @Test("A sum with no answer says why, and copies nothing", arguments: [
        ("1/0", "Can't divide by zero"), ("5 mod 0", "Can't divide by zero"), ("5 % (3 - 3)", "Can't divide by zero"), ("0^-1", "Can't divide by zero"),
        ("sqrt(-1)", "There is no such number"), ("ln(0)", "There is no such number"), ("(-8)^0.5", "There is no such number"), ("tan(90°)", "There is no such number"),
        ("(-3)!", "There is no such number"), ("9^9^9", "Too large to work out"), ("500!", "Too large to work out"), ("10^100 * 10^100", "Too large to work out"),
        ("5 km + 2 kg", "km and kg don't add up"), ("5 km in kg", "km can't become kg"), ("$5 + €3", "Rates need the internet"), ("$5 is what % of €10", "Rates need the internet"),
        ("what % of €200 is $50", "Rates need the internet"), ("% change from €50 to $100", "Rates need the internet"), ("€30/h + $5/h", "Rates need the internet"), ("sum(0, $5, €10)", "Rates need the internet"),
        ("$100 / (€50/h)", "Rates need the internet"), ("20 usd in eur", "Rates need the internet"),
        ("50 is what % of 0", "Can't divide by zero"), ("1e100 is what % of 1e-100", "Too large to work out"), ("% change from 1e-100 to 1e100", "Too large to work out"),
        ("1e100 is 1e-100% of what", "Too large to work out"), ("2.5 in hex", "Only whole numbers have one"), ("-5 in binary", "Only whole numbers have one"),
    ])
    func refusals(line: String, answer: String) {
        let reading = first(line)
        #expect(reading?.answer == answer)
        #expect(reading?.state == .refused)
        #expect(reading?.act == LineAct.none)
    }

    @Test("A sum that is still being typed shows what it comes to so far, and Return leaves it alone", arguments: [
        ("12 * 4 +", "48"), ("12 * 4 + (", "48"), ("200 + 10% -", "220"), ("(2 + 3) *", "5"), ("5 km + 3 km +", "8 km"), ("5 km + 200 m + 3", "5.2 km"),
    ])
    func partial(line: String, answer: String) {
        let reading = first(line)
        #expect(reading?.answer == answer)
        #expect(reading?.state == .partial)
        #expect(reading?.act == LineAct.none)
    }

    @Test("What is not a sum is not read as one", arguments: [
        "", " ", "42", "-5", "15%", "3.14", "iphone 15", "1.2.3", "192.168.1.1 is up", "call 98765", "a", "e", "x", "sqrt sqrt", "+", "()", "((", "$", "%", "of 5", "5 of",
        "5 apples", "3 5", "1,2,3", "v2", "2nd", "hello world", "#1", "5 5 5", "🍏 + 1", "1 + a", "sqrt", "min()", "km", "in", "5 km 3 kg", "to miles", "15% tip", "tip on 80",
        "https://a.b/1-2", "a-1", "..", "1..2", "5,,5", "=", "??", "1 + 2 and more", "$50", "50 €", "round(1,2,3)", "sqrt(2,5)", "50F is what % of 100C", "% change from 20C to 50F",
    ])
    func notSums(line: String) {
        let reading = first(line)
        #expect(reading == nil || reading?.state != .ready, "\(line): \(reading?.answer ?? "")")
    }

    @Test("Numbers are read as they are written, wherever that is", arguments: [
        ("1,234.5 + 0", "1,234.5"), ("1.234,5 + 0", "1,234.5"), ("1,234,567 + 1", "1,234,568"), ("1.234.567 + 1", "1,234,568"), ("1,00,000 + 1", "100,001"),
        ("12,34,567.5 + 0", "1,234,567.5"), ("3,5 + 1", "4.5"), ("1,50 + 1", "2.5"), ("0,125 * 8", "1"), ("12'345 + 1", "12,346"), ("12’345 + 1", "12,346"),
        ("1\u{A0}234 + 1", "1,235"), ("1\u{202F}234\u{202F}567 + 1", "1,234,568"), (".5 + .5", "1"), ("5. + 1", "6"), ("1,234 + 1", "1,235"), ("1.234 + 1", "2.234"),
        ("1234,567 + 0", "1,234.567"), ("1,234,5", ""), ("007 + 1", "8"),
    ])
    func reading(line: String, answer: String) {
        #expect((first(line)?.answer ?? "") == answer)
    }

    @Test("1,234 and 1.234 go by this place's own habit, and so do answers")
    func places() {
        #expect(first("1,234 * 2", Self.comma)?.answer == "2,468")
        #expect(first("1.234 * 2", Self.comma)?.answer == "2.468")
        #expect(first("1.234 * 2", Self.comma)?.act == .copy("2468", shown: "2.468"))
        #expect(first("7 / 2", Self.comma)?.act == .copy("3,5", shown: "3,5"))
        #expect(first("max(1,5; 2)", Self.comma)?.answer == "2")
        #expect(first("max(2,5; 2)", Self.comma)?.answer == "2,5")
        #expect(first("1234567 * 10", Self.india)?.answer == "1,23,45,670")
        #expect(first("1,00,000 * 2", Self.india)?.answer == "2,00,000")
        #expect(first("1,234 * 2", Self.swiss)?.answer == "2’468")
        #expect(first("1.234 * 2", Self.swiss)?.answer == "2.468")
        #expect(first("1 234 * 2", Self.french)?.answer == "2\u{202F}468")
        #expect(first("1 234 * 2") == nil)
        #expect(LineNumbers(locale: Locale(identifier: "en_US")) == Self.point)
        #expect(LineNumbers(locale: Locale(identifier: "de_DE")) == Self.comma)
        #expect(LineNumbers(locale: Locale(identifier: "en_IN")) == Self.india)
    }

    @Test("Return copies the digits alone")
    func copies() {
        #expect(first("1234 * 1000")?.act == .copy("1234000", shown: "1,234,000"))
        #expect(first("5 km in miles")?.act == .copy("3.10686", shown: "3.10686 mi"))
        #expect(first("2 - 5")?.act == .copy("-3", shown: "−3"))
        #expect(first("$1,299 - 15%")?.act == .copy("1104.15", shown: "$1,104.15"))
        #expect(first("50 is what % of 200")?.act == .copy("25", shown: "25%"))
        #expect(first("2^100")?.act == .copy("1.2676506e30", shown: "1.2676506 × 10³⁰"))
        #expect(first("255 in hex")?.act == .copy("0xFF", shown: "0xFF"))
    }

    @Test("The sum is written back as it was understood", arguments: [
        ("12*4+3", "12 × 4 + 3"), ("18% of 240", "18% of 240"), ("(1234+1)*2", "(1,234 + 1) × 2"), ("2(3+4", "2 × (3 + 4)"), ("sin(30)", "sin(30 rad)"),
        ("17 % 5", "17 mod 5"), ("5km + 200m", "5 km + 200 m"), ("$5k*2", "$5,000 × 2"), ("5'11\" to cm", "5 ft 11 in"), ("5² + 1", "5² + 1"), ("-3^2", "−3²"), ("18% gst on 500", "18% GST on 500"),
    ])
    func readsBack(line: String, reading: String) {
        #expect(first(line)?.reading == reading)
    }

    @Test("The answer before can go on")
    func last() {
        #expect(first("ans * 2", last: 21)?.answer == "42")
        #expect(first("ans * 2") == nil)
    }

    @Test("Units", arguments: [
        ("5 km in miles", "3.10686 mi"), ("5km to miles", "3.10686 mi"), ("1 mile to m", "1,609.344 m"), ("72F to C", "22.2222°C"), ("32 F in C", "0°C"),
        ("-40 C to F", "−40°F"), ("100 celsius in fahrenheit", "212°F"), ("300K to C", "26.85°C"), ("0 C in K", "273.15 K"), ("5 ft 11 in to cm", "180.34 cm"),
        ("5'11\" in cm", "180.34 cm"), ("5'11 in cm", "180.34 cm"), ("5 in in cm", "12.7 cm"), ("5 in cm", "12.7 cm"), ("5in to cm", "12.7 cm"), ("12 inches in feet", "1 ft"),
        ("2 kg to lb", "4.40925 lb"), ("1 lb in kg", "0.45359237 kg"), ("12 stone in kg", "76.2035 kg"), ("8 oz in g", "226.796 g"),
        ("1 GB in MB", "1,000 MB"), ("1 GiB in MiB", "1,024 MiB"), ("100 Mbps in MB/s", "12.5 MB/s"), ("8 Mb in MB", "1 MB"), ("5 mb in kb", "5,000 KB"),
        ("10 GB / 100 Mbps", "13 min 20 s"), ("90 min in hours", "1.5 h"), ("2.5 hours in minutes", "150 min"), ("1h 30m in min", "90 min"), ("90m in hours", "1.5 h"),
        ("3 days in hours", "72 h"), ("1 week in days", "7 days"), ("24 h in days", "1 day"), ("1 cup in ml", "236.588 ml"), ("2 tbsp to ml", "29.5735 ml"),
        ("1 gallon in liters", "3.78541 l"), ("60 mph in km/h", "96.56064 km/h"), ("100 km/h in mph", "62.1371 mph"), ("60 miles per hour in kph", "96.56064 km/h"),
        ("10 m/s to km/h", "36 km/h"), ("16px to rem", "1 rem"), ("1.5rem in px", "24 px"), ("12pt in px", "16 px"), ("180 deg in rad", "3.14159 rad"),
        ("1 acre in m2", "4,046.86 m²"), ("100 sq ft in m²", "9.290304 m²"), ("100 square feet to square meters", "9.290304 m²"), ("500 kcal in kJ", "2,092 kJ"),
        ("32 psi in bar", "2.20632 bar"), ("how many cm in 5 ft", "152.4 cm"), ("how many feet are in a mile", ""), ("how many mb in 2 gb", "2,000 MB"),
        ("0xff in decimal", "255"), ("255 in hex", "0xFF"), ("10 in binary", "0b1010"), ("8 to octal", "0o10"), ("5 km in mil", "3.10686 mi"),
        ("1 light year in km", "9,460,730,472,581 km"), ("1 year in days", "365.2425 days"),
        ("5ft2 in cm", "157.48 cm"), ("6ft2in in cm", "187.96 cm"), ("5ft3", "5.25 ft"), ("100ft2 in m2", "9.290304 m²"), ("6 ft2 in m2", "0.55741824 m²"),
        ("1/2 cup in ml", "118.294 ml"), ("1 1/2 cups in ml", "354.882 ml"), ("3/4 inch in mm", "19.05 mm"), ("1 Tb in GB", "125 GB"),
    ])
    func units(line: String, answer: String) {
        #expect((first(line)?.answer ?? "") == answer)
    }

    @Test("Sums of amounts", arguments: [
        ("5 km + 200 m", "5.2 km"), ("100 km / 2 h", "50 km/h"), ("300 km / 60 km/h", "5 h"), ("60 km/h * 90 min", "90 km"), ("3 m * 4 m", "12 m²"),
        ("1h 30m + 45m", "2 h 15 min"), ("2 * 45 min", "1 h 30 min"), ("10 km / 5 km", "2"), ("5 km + 10%", "5.5 km"), ("100 m / 9.58 s", "10.43841336 m/s"),
        ("5 mi / 30 min", "10 mph"), ("8 GB / 4", "2 GB"), ("max(3 km, 2 mi)", "3.218688 km"), ("6 ft - 2 in", "5.833333333 ft"),
    ])
    func amounts(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
    }

    @Test("An amount on its own is turned into what people usually want next", arguments: [
        ("5 km", "3.10686 mi"), ("72 F", "22.2222°C"), ("25°C", "77°F"), ("180 cm", "70.8661 in"), ("90 min", "1 h 30 min"), ("16 px", "1 rem"), ("60 mph", "96.56064 km/h"),
    ])
    func partners(line: String, answer: String) {
        #expect(first(line)?.answer == answer)
    }

    @Test("A height also comes in feet and inches")
    func heights() {
        let answers = LineReader.read("180 cm", in: context()).map(\.answer)
        #expect(answers.contains("5 ft 10.9 in"))
        #expect(LineReader.read("1.8 m in ft", in: context()).map(\.answer).contains("5 ft 10.9 in"))
        #expect(!LineReader.read("3 ft in cm", in: context()).map(\.answer).contains("3 ft"))
    }

    @Test("A share also comes added and taken off")
    func shares() {
        let answers = LineReader.read("18% of 240", in: context()).map(\.answer)
        #expect(answers.prefix(3) == ["43.2", "240 + 18% = 283.2", "240 − 18% = 196.8"])
    }

    @Test("Any line is read, however odd, and fast enough to do so at every key")
    func odd() {
        let marks = Array("0123456789.,+-*/^%()!=#$€'\" xemkin°²½:")
        var random = SplitMix64(seed: 42)
        let context = context()
        for _ in 0..<4000 {
            let line = String((0..<Int.random(in: 1...24, using: &random)).map { _ in marks.randomElement(using: &random)! })
            for reading in LineReader.read(line, in: context) where reading.kind == .sum {
                #expect(!reading.answer.contains("nan") && !reading.answer.contains("NaN") && !reading.answer.isEmpty, "\(line)")
            }
        }
        #expect(LineReader.read(String(repeating: "(", count: 5000), in: context).allSatisfy { $0.kind != .sum })
        #expect(LineReader.read(String(repeating: "(", count: 399), in: context).allSatisfy { $0.kind != .sum })
        #expect(LineReader.read(String(repeating: "9", count: 300) + "*2", in: context).count >= 0)
        #expect(first("5" + String(repeating: " crore", count: 40) + " + 1")?.answer == "Too large to work out")
    }

    /// Whole sums, with units where nobody would put them.
    @Test("Any units can meet", arguments: [1, 2, 3, 4] as [UInt64])
    func units(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        let context = context()
        let amounts = ["$2", "€3", "$4/h", "5", "0", "0.5", "10%", "3 km", "2 mi", "4 h", "30 min", "2 kg", "20C", "50F", "30°", "8 GB", "60 km/h", "16 px", "1/3"]
        let signs = [" + ", " - ", " * ", " / ", " mod ", " of ", " per ", "^", " x "], names = ["sum", "avg", "min", "max", "round", "log", "sqrt", "sin", "abs"]
        func sum(_ depth: Int) -> String {
            switch depth == 0 ? 0 : Int.random(in: 0...5, using: &random) {
            case 0: amounts.randomElement(using: &random)!
            case 1: "(\(sum(depth - 1)))"
            case 2: "\(names.randomElement(using: &random)!)(\(sum(depth - 1)), \(sum(depth - 1)))"
            default: sum(depth - 1) + signs.randomElement(using: &random)! + sum(depth - 1)
            }
        }
        let asks = ["", " in $", " in km", " as %", " is what % of $5", " in hex", "="]
        for _ in 0..<1500 {
            let line = sum(3) + asks.randomElement(using: &random)!
            for reading in LineReader.read(line, in: context) { #expect(!reading.answer.isEmpty && !reading.answer.contains("NaN"), "\(line)") }
        }
    }
}
