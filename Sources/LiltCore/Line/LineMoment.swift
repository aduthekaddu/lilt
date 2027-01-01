import Foundation

/// "1h 30m", "90 min", "half an hour", "2 and a half hours": a length of time in words.
enum LineDuration {
    private static let units: [(names: Set<String>, seconds: TimeInterval)] = [
        (["s", "sec", "secs", "second", "seconds"], 1), (["m", "min", "mins", "minute", "minutes"], 60),
        (["h", "hr", "hrs", "hour", "hours"], 3600), (["d", "day", "days"], 86_400), (["w", "wk", "wks", "week", "weeks"], 604_800),
    ]

    /// The most words at the start, or the end, that are a length of time.
    static func first(in words: [String], _ numbers: LineNumbers) -> (seconds: TimeInterval, count: Int)? {
        for count in (1...8).reversed() where count <= words.count {
            if let seconds = read(words.prefix(count), numbers) { return (seconds, count) }
        }
        return nil
    }

    static func last(in words: [String], _ numbers: LineNumbers) -> (seconds: TimeInterval, count: Int)? {
        for count in (1...8).reversed() where count <= words.count {
            if let seconds = read(words.suffix(count), numbers) { return (seconds, count) }
        }
        return nil
    }

    /// Whether the words beside a length say that it is another one, as in "an hour and two thirds" or "two hundred minutes".
    static func isCut(before: some Collection<String>, _ length: some BidirectionalCollection<String>, after: some Collection<String>) -> Bool {
        let before = Array(before.suffix(2)), after = Array(after.prefix(3))
        if let last = before.last {
            if last == "of" { return true }
            // "phase two 15m" is a name and a length of its own.
            if parts.contains(last), length.first?.first?.isDigit != true { return true }
            if last == "and", before.count == 2, parts.contains(before[0]) || before[0].first?.isDigit == true { return true }
        }
        // "an hour and three fifths"
        if let next = after.first, shareNames.contains(next), let last = length.last, ones[last] != nil { return true }
        return after.first == "and" && after.dropFirst(after.count > 1 && after[1] == "a" ? 2 : 1).first.map { parts.contains($0) } == true
    }

    private static let shareNames: Set<String> = ["half", "halves", "third", "thirds", "quarter", "quarters", "fifth", "fifths", "sixths", "eighths", "tenths"]

    private static let parts = shareNames.union(["dozen", "hundred", "thousand", "couple", "few"]).union(ones.keys).union(tens.keys)

    /// Ten thousand years. No calendar goes on from there.
    private static let longest: TimeInterval = 10_000 * 365 * 86_400

    /// All of `words` as one length of time, the larger units first. Every number but the last needs a unit: "1h30" is fine, "30" is not.
    static func read(_ words: ArraySlice<String>, _ numbers: LineNumbers) -> TimeInterval? {
        var rest = words.joined(separator: " ").lowercased()[...]
        var total = 0.0, unit = TimeInterval.infinity
        func within(_ length: TimeInterval) -> TimeInterval? { length > 0 && length <= longest ? length : nil }
        while !rest.isEmpty {
            if total > 0, rest.hasPrefix("and ") {
                rest = rest.dropFirst(4)
                // An hour and a half.
                if let share = shares[String(rest)] { return within(total + share * unit) }
            }
            guard let count = amount(&rest, numbers) else { return nil }
            rest = rest.drop { $0 == " " }
            let name = String(rest.prefix(while: \.isLetter))
            if name.isEmpty, rest.isEmpty, unit == 3600, count < 60 { return within(total + count * 60) }
            guard let next = units.first(where: { $0.names.contains(name) })?.seconds, next < unit else { return nil }
            rest = rest.dropFirst(name.count).drop { $0 == " " }
            unit = next
            total += count * unit
        }
        return within(total)
    }

    private static let shares = ["a half": 0.5, "half": 0.5, "a quarter": 0.25, "quarter": 0.25, "three quarters": 0.75]
    private static let marks: [Character: Double] = ["½": 0.5, "¼": 0.25, "¾": 0.75, "⅓": 1.0 / 3, "⅔": 2.0 / 3]
    private static let ones = ["one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9]
    private static let tens = ["ten": 10.0, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
                               "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
                               "eighty": 80, "ninety": 90]
    /// Longer ones first, where one begins like another.
    private static let phrases: [(words: String, count: Double)] = [
        ("three quarters of an ", 0.75), ("three quarters of a ", 0.75), ("a quarter of an ", 0.25), ("a quarter of a ", 0.25), ("quarter of an ", 0.25),
        ("quarter of a ", 0.25), ("a quarter ", 0.25), ("quarter ", 0.25), ("half an ", 0.5), ("half a ", 0.5), ("a half ", 0.5), ("half ", 0.5), ("an ", 1), ("a ", 1),
    ]

    /// How many of the unit that comes next: "2", "1.5", "1½", "3/4", "two", "twenty five", "half an" and "2 and a half".
    private static func amount(_ rest: inout Substring, _ numbers: LineNumbers) -> Double? {
        if let phrase = phrases.first(where: { rest.hasPrefix($0.words) }) {
            rest = rest.dropFirst(phrase.words.count)
            return phrase.count
        }
        var count = 0.0
        if let part = fraction(&rest) { return part }
        if let mark = rest.first, let part = marks[mark] {
            rest = rest.dropFirst()
            return part
        }
        if rest.first?.isDigit == true {
            guard let number = numbers.read(Array(rest), at: 0) else { return nil }
            rest = rest.dropFirst(number.end)
            count = number.value.double
        } else {
            let word = String(rest.prefix(while: \.isLetter))
            guard let value = ones[word] ?? tens[word] else { return nil }
            rest = rest.dropFirst(word.count)
            count = value
            // Twenty five, or twenty-five.
            if value >= 20, let join = rest.first, join == " " || join == "-" {
                let next = String(rest.dropFirst().prefix(while: \.isLetter))
                if let one = ones[next] {
                    count += one
                    rest = rest.dropFirst(1 + next.count)
                }
            }
        }
        if let mark = rest.first, let part = marks[mark] {
            rest = rest.dropFirst()
            return count + part
        }
        for (words, share) in [(" and a half ", 0.5), (" and half ", 0.5), (" and a quarter ", 0.25), (" and three quarters ", 0.75)] where rest.hasPrefix(words) {
            rest = rest.dropFirst(words.count)
            return count + share
        }
        // 1 1/2
        var after = rest.dropFirst()
        if rest.first == " ", let part = fraction(&after), part < 1 {
            rest = after
            return count + part
        }
        return count
    }

    /// 3/4, with nothing but a unit after it.
    private static func fraction(_ rest: inout Substring) -> Double? {
        let above = rest.prefix(while: \.isDigit), after = rest.dropFirst(above.count)
        guard (1...2).contains(above.count), after.first == "/" else { return nil }
        let below = after.dropFirst().prefix(while: \.isDigit)
        guard (1...2).contains(below.count), let top = Double(above), let bottom = Double(below), top > 0, bottom > 0 else { return nil }
        let end = after.dropFirst(1 + below.count)
        guard end.first == " " || end.first?.isLetter == true else { return nil }
        rest = end
        return top / bottom
    }

    /// "1 h 30 min". The two largest units that count, and no more digits than a clock.
    static func text(_ seconds: TimeInterval, numbers: LineNumbers = LineNumbers()) -> String {
        guard abs(seconds) < 100 * 365 * 86_400 else { return "\(numbers.show(Decimal(approximating: seconds / 31_556_952) ?? 0, digits: 4).text) years" }
        let size = abs(seconds)
        if size < 60 {
            return "\(numbers.show(Decimal(approximating: seconds) ?? 0, digits: 3).text) s"
        }
        var rest = Int(size.rounded())
        let parts = [(86_400, "d"), (3600, "h"), (60, "min"), (1, "s")].compactMap { length, name -> String? in
            let count = rest / length
            rest %= length
            return count > 0 ? "\(numbers.show(Decimal(count)).text) \(name)" : nil
        }
        return (seconds < 0 ? "−" : "") + parts.prefix(3).joined(separator: " ")
    }
}

/// A place whose clock the line knows.
struct LineZone: Equatable {
    var zone: TimeZone
    /// As it is written in an answer: "Tokyo", "New York", "UTC+5:30".
    var name: String

    static func named(_ words: some Sequence<String>) -> LineZone? {
        let name = words.joined(separator: " ").lowercased()
        if let offset = offset(name) { return offset }
        guard let place = places[name], let zone = TimeZone(identifier: place.identifier) else { return nil }
        return LineZone(zone: zone, name: place.name)
    }

    /// Letters that stand for a zone and nothing else. A GST filing is something to do.
    var isSure: Bool { name == name.uppercased() && name.count > 2 && !["GST", "EAT", "WET", "WEST", "WAT", "NYC", "UAE"].contains(name) }

    /// utc+5:30, gmt-3, utc
    private static func offset(_ name: String) -> LineZone? {
        guard name.hasPrefix("utc") || name.hasPrefix("gmt") else { return nil }
        let rest = name.dropFirst(3).filter { $0 != " " }
        guard let sign = rest.first else { return LineZone(zone: .gmt, name: name.uppercased()) }
        guard sign == "+" || sign == "-" || sign == "−" else { return nil }
        let parts = rest.dropFirst().split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(parts.count), let hours = parts[0], (0...14).contains(hours) else { return nil }
        let minutes = parts.count == 2 ? parts[1] : 0
        guard let minutes, (0..<60).contains(minutes) else { return nil }
        let seconds = (sign == "+" ? 1 : -1) * (hours * 3600 + minutes * 60)
        return TimeZone(secondsFromGMT: seconds).map {
            LineZone(zone: $0, name: "\(name.prefix(3).uppercased())\(sign == "+" ? "+" : "−")\(hours)\(minutes > 0 ? ":" + (minutes < 10 ? "0" : "") + "\(minutes)" : "")")
        }
    }

    /// Every city macOS has a clock for, and what people say instead.
    private static let places: [String: (identifier: String, name: String)] = {
        var result: [String: (identifier: String, name: String)] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers where identifier.contains("/") {
            let city = String(identifier.split(separator: "/").last!).replacing("_", with: " ")
            result[city.lowercased()] = (identifier, city)
        }
        for (identifier, names) in otherNames {
            for name in names.split(separator: ",").map(String.init) { result[name.lowercased()] = (identifier, name) }
        }
        return result
    }()

    /// Short names follow the clocks of the place, summer time included, since that is what people mean by "9am PST" in July.
    private static let otherNames: [(String, String)] = [
        ("Asia/Kolkata", "IST,India,Kolkata,Calcutta,Delhi,New Delhi,Mumbai,Bombay,Bangalore,Bengaluru,Pune,Chennai,Hyderabad,Ahmedabad,Jaipur,Gurgaon,Noida,Goa"),
        ("America/Los_Angeles", "PT,PST,PDT,Pacific,California,San Francisco,SF,LA,San Diego,San Jose,Seattle,Portland,Las Vegas,Cupertino,Silicon Valley"),
        ("America/Denver", "MT,MST,MDT,Mountain,Colorado,Salt Lake City"),
        ("America/Chicago", "CT,CST,CDT,Central,Texas,Austin,Dallas,Houston,Minneapolis,New Orleans"),
        ("America/New_York", "ET,EST,EDT,Eastern,NYC,NY,Boston,Washington,Washington DC,DC,Miami,Atlanta,Philadelphia,Florida"),
        ("America/Toronto", "Ottawa,Montreal"), ("America/Sao_Paulo", "Brazil,Rio,Rio de Janeiro,São Paulo,Brasilia"),
        ("Europe/London", "BST,UK,England,Britain,Scotland,Edinburgh,Manchester,Cambridge,Oxford"),
        ("Europe/Lisbon", "WET,WEST,Portugal,Porto"), ("Europe/Paris", "CET,CEST,France,Lyon,Nice"),
        ("Europe/Berlin", "Germany,Munich,Hamburg,Frankfurt,Cologne"), ("Europe/Madrid", "Spain,Barcelona,Valencia"),
        ("Europe/Rome", "Italy,Milan,Florence,Naples"), ("Europe/Amsterdam", "Netherlands,Rotterdam"), ("Europe/Zurich", "Switzerland,Geneva,Basel"),
        ("Europe/Athens", "EET,EEST,Greece"), ("Europe/Kyiv", "Ukraine,Kyiv,Kiev"), ("Europe/Moscow", "MSK,Russia,St Petersburg"),
        ("Europe/Stockholm", "Sweden"), ("Europe/Oslo", "Norway"), ("Europe/Copenhagen", "Denmark"), ("Europe/Helsinki", "Finland"),
        ("Europe/Warsaw", "Poland,Krakow"), ("Europe/Vienna", "Austria"), ("Europe/Dublin", "Ireland"), ("Europe/Istanbul", "Turkey"),
        ("Asia/Dubai", "GST,UAE,Abu Dhabi"), ("Asia/Riyadh", "Saudi Arabia,Jeddah"), ("Asia/Jerusalem", "Israel,Tel Aviv"),
        ("Asia/Karachi", "PKT,Pakistan,Lahore,Islamabad"), ("Asia/Dhaka", "Bangladesh"), ("Asia/Colombo", "Sri Lanka"), ("Asia/Kathmandu", "Nepal,Kathmandu"),
        ("Asia/Singapore", "SGT"), ("Asia/Hong_Kong", "HKT"), ("Asia/Shanghai", "China,Beijing,Shenzhen,Guangzhou,Hangzhou"),
        ("Asia/Tokyo", "JST,Japan,Osaka,Kyoto"), ("Asia/Seoul", "KST,Korea,South Korea,Busan"), ("Asia/Bangkok", "Thailand,Phuket"),
        ("Asia/Jakarta", "WIB,Indonesia"), ("Asia/Makassar", "Bali"), ("Asia/Manila", "Philippines"), ("Asia/Ho_Chi_Minh", "Vietnam,Hanoi,Saigon"),
        ("Asia/Kuala_Lumpur", "Malaysia"), ("Asia/Taipei", "Taiwan"),
        ("Australia/Sydney", "AEST,AEDT,Canberra"), ("Australia/Perth", "AWST"), ("Pacific/Auckland", "NZST,NZDT,New Zealand,Wellington"),
        ("Pacific/Honolulu", "HST,Hawaii"), ("America/Anchorage", "AKST,AKDT,Alaska"), ("America/Argentina/Buenos_Aires", "Argentina"),
        ("Africa/Johannesburg", "SAST,South Africa,Cape Town"), ("Africa/Nairobi", "EAT,Kenya"), ("Africa/Cairo", "Egypt"), ("Africa/Lagos", "WAT,Nigeria"),
    ]
}

/// Clock times, time zones and dates, read against one moment in one place.
struct LineMoment {
    struct Found: Equatable {
        enum Kind { case time, date }
        var kind: Kind
        var answer: String
        var reading: String
    }

    var now: Date
    var calendar: Calendar
    var numbers: LineNumbers

    private var locale: Locale { calendar.locale ?? .current }

    // MARK: Clock times

    struct Clock: Equatable {
        enum Form {
            /// One time and no other: 3pm, 15:30, 05:30, noon.
            case exact
            /// 5:30, which is twice a day where the clock has am and pm.
            case halfDay
            /// 5, which is so everywhere.
            case bare
        }

        /// Minutes since midnight. Nil is now.
        var minutes: Int?
        var words: Int
        var form = Form.exact
    }

    /// The part of the day that words name. A night goes on after midnight.
    enum Half { case morning, later, night }

    /// The time at the start of `words`: 3pm, 3:30 pm, 15:30, noon, now. With `allowsBare`, 5 is one too, and with `allowsDigits` 0630.
    static func clock(_ words: some Collection<String>, allowsBare: Bool = false, allowsDigits: Bool = false) -> Clock? {
        let words = Array(words.prefix(2))
        guard let first = words.first?.lowercased() else { return nil }
        switch first {
        case "now": return Clock(minutes: nil, words: 1)
        case "noon", "midday": return Clock(minutes: 12 * 60, words: 1)
        case "midnight": return Clock(minutes: 0, words: 1)
        default: break
        }
        let digits = first.prefix { $0.isDigit || $0 == ":" || $0 == "." }
        if allowsDigits, digits == first, (3...4).contains(digits.count), let value = Int(digits) {
            guard value / 100 < 24, value % 100 < 60 else { return nil }
            return Clock(minutes: value / 100 * 60 + value % 100, words: 1, form: first.hasPrefix("0") || !(100..<1300).contains(value) ? .exact : .halfDay)
        }
        var half = String(first.dropFirst(digits.count)), used = 1
        if half.isEmpty, words.count == 2, let next = Self.halves[words[1].lowercased()] { half = next; used = 2 }
        let parts = digits.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "." }.map(String.init)
        guard let hour = Int(parts[0]), parts[0].count <= 2, parts.count <= 2 else { return nil }
        var minute = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let value = Int(parts[1]), value < 60 else { return nil }
            minute = value
        }
        if let half = halves[half] {
            guard (1...12).contains(hour) else { return nil }
            return Clock(minutes: (hour % 12 + (half == "pm" ? 12 : 0)) * 60 + minute, words: used)
        }
        // 15.30 is a number. 15:30 is a time.
        guard half.isEmpty, hour < 24, digits.contains(":") || (allowsBare && parts.count == 1) else { return nil }
        let isTwice = (1...12).contains(hour) && !first.hasPrefix("0")
        return Clock(minutes: hour * 60 + minute, words: 1, form: !isTwice ? .exact : parts.count == 1 ? .bare : .halfDay)
    }

    private static let halves = ["am": "am", "a.m.": "am", "a.m": "am", "a": "am", "pm": "pm", "p.m.": "pm", "p.m": "pm", "p": "pm"]

    /// Whether it can be meant in the morning and in the afternoon.
    func isTwice(_ clock: Clock) -> Bool {
        switch clock.form {
        case .exact: false
        case .halfDay: hasHalves
        case .bare: true
        }
    }

    /// Clocks here show am and pm.
    private var hasHalves: Bool { [.oneToTwelve, .zeroToEleven].contains(locale.hourCycle) }

    /// The next moment that a clock here shows this time. "at 5" is the next of 5 in the morning and 5 in the afternoon.
    /// On a day that is named, a time that can be both is the one people are awake at. Nil if the time has passed on that day.
    func next(_ clock: Clock, on day: Date? = nil, half: Half? = nil, isTonight: Bool = false) -> Date? {
        guard let minutes = clock.minutes else { return day == nil ? now : nil }
        let both = isTwice(clock) ? [minutes % 720, minutes % 720 + 720] : [minutes]
        // A night goes on into the next day.
        let isLate = half == .night && (both.count == 2 ? minutes % 720 : minutes) < 5 * 60
        let times = both.count == 1 || half == nil ? both : [both[half == .morning || isLate ? 0 : 1]]
        guard let day else {
            return times.compactMap { calendar.nextDate(after: now, matching: DateComponents(hour: $0 / 60, minute: $0 % 60), matchingPolicy: .nextTime) }.min()
        }
        let isToday = calendar.isDate(day, inSameDayAs: now)
        // After midnight the night that began yesterday is still tonight, but not "friday night".
        let days = isLate ? (isTonight ? [day] : []) + [calendar.date(byAdding: .day, value: 1, to: day)].compactMap(\.self) : [day]
        let dates = days.flatMap { day in
            (times.count == 1 || isToday ? times : [Self.daytime(minutes)]).compactMap { calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: day) }
        }
        return dates.filter { $0 > now }.min()
    }

    /// Seven to noon is in the morning, and the rest after it.
    private static func daytime(_ minutes: Int) -> Int { minutes % 720 + (minutes % 720 < 7 * 60 ? 720 : 0) }

    /// What the words beside a time of day say about the day.
    struct Day: Equatable {
        var date: Date?
        var half: Half?
        /// A day that Lilt could only guess, such as next Friday, or one that comes again and again.
        var isUnsure = false
        var isTonight = false
    }

    /// Even "on the 5th of January 2027" fits in six words.
    static let dayLengths = 1...6

    /// The day in all of `words`: "tomorrow", "on friday", "tonight", "tomorrow morning", "in the evening", "25 dec".
    func day(_ words: some Collection<String>) -> Day? {
        guard Self.dayLengths.contains(words.count) else { return nil }
        var words = Array(words)
        guard let last = words.last else { return nil }
        if words.count == 1 {
            switch last {
            case "tonight": return Day(date: calendar.startOfDay(for: now), half: .night, isTonight: true)
            case "yesterday": return Day(isUnsure: true)
            case "now": return nil
            default: break
            }
        }
        if ["every", "each", "next", "last"].contains(words[0]) {
            guard words.count == 2, ["day", "week", "weekday", "weekend", "month", "year", "morning", "evening", "night"].contains(last) || self.day([last]) != nil else { return nil }
            return Day(isUnsure: true)
        }
        if let half = Self.dayHalves[last] {
            words.removeLast()
            if words == ["in", "the"] || words == ["at"] { return Day(half: half) }
            if words == ["this"] { return Day(date: calendar.startOfDay(for: now), half: half, isTonight: half == .night) }
            guard !words.isEmpty, var day = self.day(words), day.half == nil, day.date != nil else { return nil }
            day.half = half
            return day
        }
        if words.count > 1, ["on", "this", "coming"].contains(words[0]) { words.removeFirst() }
        // On the 5th, but not in the sun.
        if words.count > 1, words[0] == "the", words[1] != "sun" { words.removeFirst() }
        if words.count == 1 {
            if ["daily", "weekly", "monthly", "everyday", "weekday", "weekdays", "weekend", "weekends"].contains(words[0]) { return Day(isUnsure: true) }
            words[0] = Self.shortWeekdays[words[0]] ?? words[0]
            // "this thursday at 5pm", said on a Thursday.
            if Self.weekdays.firstIndex(of: words[0]) == calendar.component(.weekday, from: now) - 1 { return Day(date: calendar.startOfDay(for: now)) }
        }
        return date(words).map { Day(date: $0) }
    }

    private static let shortWeekdays = ["sun": "sunday", "mon": "monday", "tue": "tuesday", "tues": "tuesday", "wed": "wednesday", "thu": "thursday",
                                        "thur": "thursday", "thurs": "thursday", "fri": "friday", "sat": "saturday"]

    /// Words that are written like a day, also where there is no such day or it cannot be told which: "30 feb", "on the 5th", "on 5/1",
    /// "2027-02-30" and "in march". `next` is the word after them: "on 5th avenue" is a place.
    static func isLikeDay(_ words: some Collection<String>, before next: String? = nil) -> Bool {
        var words = words.filter { $0 != "the" && $0 != "of" }
        let link = words.first == "on" || words.first == "in" ? words.removeFirst() : ""
        let isNumber = { (word: String) in word.first?.isNumber == true && ["", "st", "nd", "rd", "th"].contains(word.drop { $0.isNumber }) }
        if words.count(where: { month($0) != nil }) == 1 {
            return words.count == 1 ? !link.isEmpty : words.count < 4 && words.allSatisfy { month($0) != nil || isNumber($0) }
        }
        guard words.count == 1 else { return false }
        let places: Set<String> = ["avenue", "ave", "street", "st", "road", "floor", "level", "row", "page", "line", "place", "hole", "grade"]
        if link == "on", isNumber(words[0]) { return next.map { !places.contains($0) } ?? true }
        // Not a phone number, and 1.2.3 is a version unless "on" is before it.
        let parts = words[0].split(omittingEmptySubsequences: false) { "/-.".contains($0) }
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return false }
        let short = parts.count { $0.count < 3 }
        if parts.count == 3, short == 2 { return parts[0].count == 4 || parts[2].count == 4 }
        return short == parts.count && (link == "on" && parts.count == 2 || parts.count == 3 && (link == "on" || !words[0].contains(".")))
    }

    private static let dayHalves: [String: Half] = ["morning": .morning, "afternoon": .later, "evening": .later, "night": .night]

    /// The zone at the start of `words`, and how many of them it takes: "UTC", "Tokyo time", "in New York". It is not sure where they can
    /// be about something else: "at 9am ET standup" is likely on another clock, and "at 6pm PT session" and "at 5pm Paris trip" are not.
    /// `names` are the same words as they were typed.
    func zone(in words: some Collection<String>, _ names: some Collection<String>) -> (zone: LineZone, count: Int, isSure: Bool, isLikely: Bool)? {
        let words = Array(words), names = Array(names), start = words.first == "in" ? 1 : 0
        for count in (1...3).reversed() where start + count <= words.count {
            let end = start + count
            guard let zone = LineZone.named(words[start..<end]) else { continue }
            // These are zones in capitals and nowhere else.
            if start == 0, ["eat", "west", "wet"].contains(words[0]), names[0] != names[0].uppercased() { return nil }
            let next = end < words.count ? words[end] : ""
            if next == "time" { return (zone, end + 1, true, true) }
            let isAlone = ["", "to", "for", "about", "that", "and"].contains(next)
            let isBeforeDay = (1...4).contains { end + $0 <= words.count && day(words[end..<(end + $0)]) != nil }
            if start == 1 || zone.isSure || isAlone || isBeforeDay { return (zone, end, true, true) }
            if ["ET", "PT", "CT", "MT"].contains(zone.name) { return (zone, end, false, !["session", "sessions", "scan", "appointment", "visit", "exam"].contains(next)) }
            return names[0].first?.isUppercase == true ? (zone, end, false, false) : nil
        }
        return nil
    }

    /// Today at this time, on the clock of `zone`.
    private func today(_ clock: Clock, in zone: TimeZone) -> Date? {
        guard let minutes = clock.minutes else { return now }
        let time = isTwice(clock) ? Self.daytime(minutes) : minutes
        var calendar = calendar
        calendar.timeZone = zone
        return calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: now)
    }

    func time(_ date: Date, in zone: TimeZone? = nil) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: zone ?? calendar.timeZone)).replacing("\u{202F}", with: " ")
    }

    // MARK: Reading

    func read(_ line: String) -> [Found] {
        guard line.count <= 80 else { return [] }
        let words = Self.words(line)
        guard !words.isEmpty else { return [] }
        return here(words) ?? clocks(words) ?? shifted(words) ?? dates(words) ?? []
    }

    /// Words in small letters, with signs that join two times standing alone.
    static func words(_ line: String) -> [String] {
        var line = line.lowercased().replacing("−", with: "-").replacing("–", with: "-").replacing("→", with: " to ").replacing("->", with: " to ")
        if !line.contains("utc"), !line.contains("gmt") { line = line.replacing("+", with: " + ") }
        var words = line.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",?!;")) }.filter { !$0.isEmpty }
        // 9am-5pm and 9:00-17:30
        if let index = words.firstIndex(where: { $0.contains("-") && $0.count > 3 }) {
            let parts = words[index].split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2, clock([parts[0]]) != nil, clock([parts[1]]) != nil { words.replaceSubrange(index...index, with: [parts[0], "-", parts[1]]) }
        }
        return words
    }

    /// "time in Tokyo", "Tokyo time" and "now in Tokyo".
    private func here(_ words: [String]) -> [Found]? {
        var rest = words[...]
        let asks: [[String]] = [["what", "time", "is", "it", "in"], ["what", "is", "the", "time", "in"], ["what's", "the", "time", "in"],
                                ["current", "time", "in"], ["time", "in"], ["time", "at"], ["now", "in"], ["time"]]
        if let ask = asks.first(where: { words.starts(with: $0) }) {
            rest = words.dropFirst(ask.count)
        } else if let last = words.last, ["time", "now"].contains(last) {
            rest = words.dropLast()
        } else {
            return nil
        }
        guard let place = LineZone.named(rest) else { return nil }
        let gap = TimeInterval(place.zone.secondsFromGMT(for: now) - calendar.timeZone.secondsFromGMT(for: now))
        let distance = gap == 0 ? "Same time as here" : "\(LineDuration.text(abs(gap), numbers: numbers)) \(gap > 0 ? "ahead of" : "behind") here"
        return [Found(kind: .time, answer: "\(time(now, in: place.zone)) in \(place.name)\(otherDay(now, in: place.zone, seenFrom: calendar.timeZone))",
                      reading: distance)]
    }

    /// "3pm in Tokyo", "9am PT to IST", "3pm Tokyo" and "9:30 to 17:15".
    private func clocks(_ words: [String]) -> [Found]? {
        var words = words[...]
        if let first = words.first, ["from", "between"].contains(first) { words = words.dropFirst() }
        guard let clock = Self.clock(words) else { return nil }
        let rest = words.dropFirst(clock.words)
        guard let first = rest.first else { return nil }

        if ["to", "-", "until", "till", "and"].contains(first), let end = Self.clock(rest.dropFirst()), rest.count == 1 + end.words,
           let from = clock.minutes, let to = end.minutes {
            let start = isTwice(clock) ? Self.daytime(from) : from
            // Ends the next day where it would end before it starts. An end that can be both is the one that comes first.
            let lengths = (isTwice(end) ? [to % 720, to % 720 + 720] : [to]).map { ($0 - start + 1440) % 1440 }.filter { $0 > 0 }
            guard let length = lengths.min() else { return nil }
            let stop = (start + length) % 1440
            let day = calendar.startOfDay(for: now)
            func text(_ minutes: Int) -> String { calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day).map { time($0) } ?? "" }
            return [Found(kind: .time, answer: LineDuration.text(TimeInterval(length * 60), numbers: numbers),
                          reading: "\(text(start)) to \(text(stop))\(stop < start ? " the next day" : "")")]
        }

        let links: Set<String> = ["in", "to", "into", "as", "at"]
        let link = rest.firstIndex(where: links.contains) ?? rest.endIndex
        let before = rest[..<link], after = rest[link...].dropFirst()
        let isHere = ["here", "local", "local time", "my time"].contains(after.joined(separator: " "))
        if before.isEmpty {
            guard let place = LineZone.named(after.last == "time" ? after.dropLast() : after) else { return nil }
            // It can be meant either way, so both are there and each says which it is.
            var found = [convert(clock, from: nil, to: place)]
            if clock.minutes != nil, place.zone.secondsFromGMT(for: now) != calendar.timeZone.secondsFromGMT(for: now) {
                found.append(convert(clock, from: place, to: nil))
            }
            return found.compactMap(\.self)
        }
        guard let from = LineZone.named(before.last == "time" ? before.dropLast() : before) else { return nil }
        if link == rest.endIndex || isHere { return convert(clock, from: from, to: nil).map { [$0] } }
        return LineZone.named(after).flatMap { convert(clock, from: from, to: $0) }.map { [$0] }
    }

    private func convert(_ clock: Clock, from: LineZone?, to: LineZone?) -> Found? {
        let source = from?.zone ?? calendar.timeZone, target = to?.zone ?? calendar.timeZone
        guard let date = today(clock, in: source) else { return nil }
        let day = otherDay(date, in: target, seenFrom: source)
        return Found(kind: .time, answer: "\(time(date, in: target)) \(to.map { "in \($0.name)" } ?? "here")\(day)",
                     reading: "\(time(date, in: source)) \(from.map { "in \($0.name)" } ?? "here")")
    }

    /// ", the next day" where the two places are not on the same date.
    private func otherDay(_ date: Date, in zone: TimeZone, seenFrom other: TimeZone) -> String {
        var there = calendar, here = calendar
        there.timeZone = zone
        here.timeZone = other
        let first = there.dateComponents([.year, .month, .day], from: date), second = here.dateComponents([.year, .month, .day], from: date)
        if first == second { return "" }
        let isLater = zone.secondsFromGMT(for: date) > other.secondsFromGMT(for: date)
        return isLater ? ", the next day" : ", the day before"
    }

    /// "now + 90 min", "3pm - 45 min", "90 min before 6pm", "45 min from now" and "2h ago".
    private func shifted(_ words: [String]) -> [Found]? {
        func found(_ date: Date, from start: Date, by seconds: TimeInterval, _ words: String) -> [Found] {
            let moved = date.addingTimeInterval(seconds)
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: moved)).day ?? 0
            let day = days == 0 ? "" : days == 1 ? ", the next day" : days == -1 ? ", the day before" : ", \(self.date(moved))"
            return [Found(kind: .time, answer: time(moved) + day, reading: words)]
        }
        if let clock = Self.clock(words) {
            let rest = words.dropFirst(clock.words)
            guard let sign = rest.first, ["+", "-", "plus", "minus"].contains(sign), let length = LineDuration.read(rest.dropFirst(), numbers),
                  let start = today(clock, in: calendar.timeZone) else { return nil }
            let isPlus = sign == "+" || sign == "plus"
            return found(start, from: start, by: isPlus ? length : -length,
                         "\(LineDuration.text(length, numbers: numbers)) \(isPlus ? "after" : "before") \(clock.minutes == nil ? "now" : time(start))")
        }
        // "in 3 weeks" is a date. "in 20 min" is more likely a timer.
        if words[0] == "in", let length = LineDuration.read(words.dropFirst(), numbers), length.truncatingRemainder(dividingBy: 86_400) == 0 {
            return day(from: now, by: Int(length / 86_400), "\(count(Int(length / 86_400), "days")) from today")
        }
        guard let length = LineDuration.first(in: words, numbers) else { return nil }
        let rest = Array(words.dropFirst(length.count)), text = LineDuration.text(length.seconds, numbers: numbers)
        // Whole days move the date and leave the clock alone.
        let isDays = length.seconds.truncatingRemainder(dividingBy: 86_400) == 0
        if rest == ["from", "now"] || rest == ["later"] || rest == ["ago"] {
            let isLater = rest != ["ago"]
            if isDays { return day(from: now, by: Int(length.seconds / 86_400) * (isLater ? 1 : -1), "\(text) \(isLater ? "from today" : "ago")") }
            return found(now, from: now, by: isLater ? length.seconds : -length.seconds, "\(text) \(isLater ? "from now" : "ago")")
        }
        guard let link = rest.first, ["before", "after", "from"].contains(link) else { return nil }
        let sign: Double = link == "before" ? -1 : 1
        if let clock = Self.clock(rest.dropFirst()), rest.count == 1 + clock.words, let start = today(clock, in: calendar.timeZone) {
            return found(start, from: start, by: sign * length.seconds, "\(text) \(link == "before" ? "before" : "after") \(clock.minutes == nil ? "now" : time(start))")
        }
        guard isDays, let start = date(Array(rest.dropFirst())) else { return nil }
        return day(from: start, by: Int(sign * length.seconds / 86_400), "\(text) \(link == "before" ? "before" : "after") \(date(start))")
    }

    private func day(from start: Date, by days: Int, _ words: String) -> [Found]? {
        calendar.date(byAdding: .day, value: days, to: start).map { [Found(kind: .date, answer: date($0), reading: words)] }
    }

    // MARK: Dates

    /// "Fri, Dec 25, 2026"
    func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).day().month(.abbreviated).year())
    }

    /// "days until 25 dec", "days since 2024-01-01", "days between … and …", "today + 45 days", "25 dec".
    private func dates(_ words: [String]) -> [Found]? {
        var rest = words[...]
        if rest.starts(with: ["how", "many"]) { rest = rest.dropFirst(2) }
        if let unit = rest.first, let length = Self.lengths[unit], rest.count > 2 {
            let link = rest[rest.startIndex + 1], after = Array(rest.dropFirst(2))
            let from: Date, to: Date
            switch link {
            case "until", "till", "to", "before":
                guard let end = date(after) else { return nil }
                (from, to) = (now, end)
            case "since", "from", "after":
                guard let start = date(after, isPast: true) else { return nil }
                (from, to) = (start, now)
            case "between":
                guard let and = after.firstIndex(where: { $0 == "and" || $0 == "to" }),
                      let start = date(Array(after[..<and])), let end = date(Array(after[(and + 1)...])) else { return nil }
                (from, to) = (min(start, end), max(start, end))
            default: return nil
            }
            guard let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day else { return nil }
            let answer = length == 1 || days % 7 == 0 ? count(days / length, unit) : "\(count(days / 7, "weeks")) \(count(days % 7, "days"))"
            let reading = link == "between" ? "\(date(from)) to \(date(to))" : ["until", "till", "to", "before"].contains(link) ? "Until \(date(to))" : "Since \(date(from))"
            return [Found(kind: .date, answer: answer, reading: reading)]
        }
        for ask in [["what", "day", "is"], ["what", "day", "was"], ["when", "is"]] where rest.starts(with: ask) { rest = rest.dropFirst(ask.count) }
        if let sign = rest.firstIndex(where: { ["+", "-", "plus", "minus"].contains($0) }), sign > rest.startIndex, let start = date(Array(rest[..<sign])),
           let length = LineDuration.read(rest[(sign + 1)...], numbers), length.truncatingRemainder(dividingBy: 86_400) == 0 {
            let isPlus = ["+", "plus"].contains(rest[sign]), days = Int(length / 86_400)
            return day(from: start, by: isPlus ? days : -days, "\(count(days, "days")) \(isPlus ? "after" : "before") \(date(start))")
        }
        // 12/3/2027 is two days, unless one of them is on no calendar.
        let days = rest.count == 1 ? numbered(rest.first!) : []
        let found = (days.isEmpty ? [date(Array(rest))].compactMap(\.self) : days).map { Found(kind: .date, answer: date($0), reading: distance(to: $0)) }
        return found.isEmpty ? nil : found
    }

    private func distance(to day: Date) -> String {
        switch calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0 {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        case let days where days > 0: "In \(count(days, "days"))"
        case let days: "\(count(-days, "days")) ago"
        }
    }

    private static let lengths = ["day": 1, "days": 1, "week": 7, "weeks": 7]

    private func count(_ number: Int, _ unit: String) -> String {
        let one = unit.hasPrefix("day") ? "day" : "week"
        return "\(numbers.show(Decimal(number)).text) \(abs(number) == 1 ? one : one + "s")"
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let longMonths = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let feasts: [String: (month: Int, day: Int)] = [
        "christmas": (12, 25), "christmas day": (12, 25), "xmas": (12, 25), "christmas eve": (12, 24), "new year": (1, 1), "new years": (1, 1),
        "new year's": (1, 1), "new year's day": (1, 1), "new year's eve": (12, 31), "halloween": (10, 31), "valentine's day": (2, 14), "valentines day": (2, 14),
    ]

    private static func month(_ word: String) -> Int? {
        (months.firstIndex(of: word) ?? longMonths.firstIndex(of: word) ?? (word == "sept" ? 8 : nil)).map { $0 + 1 }
    }

    /// The day that all of `words` name. Without a year it is the next one, or the last one with `isPast`.
    /// 3/4 is no day, because it is a different one in different places and a share everywhere.
    private func date(_ typed: [String], isPast: Bool = false) -> Date? {
        // "the 5th of january"
        var words = typed
        if words.count > 1, words[0] == "the" { words.removeFirst() }
        if words.count > 2, words[1] == "of" { words.remove(at: 1) }
        let name = words.joined(separator: " "), today = calendar.startOfDay(for: now)
        switch name {
        case "today", "now": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        case "day after tomorrow": return calendar.date(byAdding: .day, value: 2, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        default: break
        }
        if words.count == 1, let weekday = Self.weekdays.firstIndex(of: name) {
            return calendar.nextDate(after: isPast ? today : now, matching: DateComponents(weekday: weekday + 1), matchingPolicy: .nextTime,
                                     direction: isPast ? .backward : .forward).map(calendar.startOfDay)
        }
        if words.count == 1 {
            let parts = name.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 3, parts[0].count == 4, parts.allSatisfy({ $0.allSatisfy(\.isDigit) }),
               let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) { return self.day(year, month, day) }
            if let day = numbered(name).first { return day }
        }
        if let feast = Self.feasts[name] { return nearest(feast.month, feast.day, isPast: isPast) }
        guard (2...3).contains(words.count) else { return nil }
        let dayNumber = { (word: String) -> Int? in
            let digits = word.prefix(while: \.isDigit)
            return ["", "st", "nd", "rd", "th"].contains(word.dropFirst(digits.count)) && digits.count <= 2 ? Int(digits) : nil
        }
        let found = Self.month(words[0]).flatMap { month in dayNumber(words[1]).map { (month, $0) } }
            ?? Self.month(words[1]).flatMap { month in dayNumber(words[0]).map { (month, $0) } }
        guard let found else { return nil }
        if words.count == 2 { return nearest(found.0, found.1, isPast: isPast) }
        guard words[2].count == 4, words[2].allSatisfy(\.isDigit), let year = Int(words[2]) else { return nil }
        return day(year, found.0, found.1)
    }

    /// The days that 12/3/2027, 12-3-2027 or 12.3.2027 can be: first in the order that this place writes them, then the other way round.
    private func numbered(_ word: String) -> [Date] {
        guard let mark = word.first(where: { "/-.".contains($0) }) else { return [] }
        let parts = word.split(separator: mark, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].count == 4, parts.prefix(2).allSatisfy({ (1...2).contains($0.count) }), parts.allSatisfy({ $0.allSatisfy(\.isDigit) }),
              let first = Int(parts[0]), let second = Int(parts[1]), let year = Int(parts[2]) else { return [] }
        let order = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "d/M/y"
        let isDayFirst = (order.firstIndex(of: "d") ?? order.startIndex) < (order.firstIndex(of: "M") ?? order.endIndex)
        let ways = [isDayFirst ? (second, first) : (first, second)] + (first == second ? [] : [isDayFirst ? (first, second) : (second, first)])
        return ways.compactMap { day(year, $0.0, $0.1) }
    }

    /// Nil for a day that is on no calendar, such as February 30.
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let real = calendar.dateComponents([.year, .month, .day], from: date)
        return real.year == year && real.month == month && real.day == day ? date : nil
    }

    private func nearest(_ month: Int, _ day: Int, isPast: Bool) -> Date? {
        let today = calendar.startOfDay(for: now), year = calendar.component(.year, from: now)
        // A leap day can be up to eight years away.
        let years = isPast ? Array((0...8).map { year - $0 }) : Array((0...8).map { year + $0 })
        return years.lazy.compactMap { self.day($0, month, day) }.first { isPast ? $0 <= today : $0 >= today }
    }
}
