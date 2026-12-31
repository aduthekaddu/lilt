import Foundation

/// "1h 30m", "90 min", "half an hour": a length of time in words.
enum LineDuration {
    private static let units: [(names: Set<String>, seconds: TimeInterval)] = [
        (["s", "sec", "secs", "second", "seconds"], 1), (["m", "min", "mins", "minute", "minutes"], 60),
        (["h", "hr", "hrs", "hour", "hours"], 3600), (["d", "day", "days"], 86_400), (["w", "wk", "wks", "week", "weeks"], 604_800),
    ]

    /// The most words at the start, or the end, that are a length of time.
    static func first(in words: [String]) -> (seconds: TimeInterval, count: Int)? {
        for count in (1...8).reversed() where count <= words.count {
            if let seconds = read(words.prefix(count)) { return (seconds, count) }
        }
        return nil
    }

    static func last(in words: [String]) -> (seconds: TimeInterval, count: Int)? {
        for count in (1...8).reversed() where count <= words.count {
            if let seconds = read(words.suffix(count)) { return (seconds, count) }
        }
        return nil
    }

    /// Ten thousand years. No calendar goes on from there.
    private static let longest: TimeInterval = 10_000 * 365 * 86_400

    /// All of `words` as one length of time, the larger units first. Every number but the last needs a unit: "1h30" is fine, "30" is not.
    static func read(_ words: ArraySlice<String>) -> TimeInterval? {
        var rest = words.joined(separator: " ").lowercased()[...]
        var total = 0.0, unit = TimeInterval.infinity
        while !rest.isEmpty {
            if total > 0, rest.hasPrefix("and ") { rest = rest.dropFirst(4) }
            let count: Double
            if let word = ["half an ", "half a ", "half ", "an ", "a "].first(where: rest.hasPrefix) {
                count = word.hasPrefix("half") ? 0.5 : 1
                rest = rest.dropFirst(word.count)
            } else {
                let number = rest.prefix { $0.isDigit || $0 == "." || $0 == "," }
                guard number.first?.isDigit == true, number.last?.isDigit == true,
                      let value = Double(number.replacing(",", with: ".")) else { return nil }
                rest = rest.dropFirst(number.count)
                count = value
            }
            rest = rest.drop { $0 == " " }
            let name = String(rest.prefix(while: \.isLetter))
            if name.isEmpty, rest.isEmpty, unit == 3600, count < 60 { return total + count * 60 }
            guard let next = units.first(where: { $0.names.contains(name) })?.seconds, next < unit else { return nil }
            rest = rest.dropFirst(name.count).drop { $0 == " " }
            unit = next
            total += count * unit
        }
        return total > 0 && total <= longest ? total : nil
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
        /// Minutes since midnight. Nil is now.
        var minutes: Int?
        var words: Int
    }

    /// The time at the start of `words`: 3pm, 3:30 pm, 15:30, noon, now. With `allowsBare`, 5 is one too, whichever of its two comes first.
    static func clock(_ words: some Collection<String>, allowsBare: Bool = false) -> Clock? {
        let words = Array(words.prefix(2))
        guard let first = words.first?.lowercased() else { return nil }
        switch first {
        case "now": return Clock(minutes: nil, words: 1)
        case "noon", "midday": return Clock(minutes: 12 * 60, words: 1)
        case "midnight": return Clock(minutes: 0, words: 1)
        default: break
        }
        let digits = first.prefix { $0.isDigit || $0 == ":" || $0 == "." }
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
        return Clock(minutes: hour * 60 + minute, words: 1)
    }

    private static let halves = ["am": "am", "a.m.": "am", "a.m": "am", "a": "am", "pm": "pm", "p.m.": "pm", "p.m": "pm", "p": "pm"]

    /// The next moment that a clock here shows this time.
    func next(_ clock: Clock, isBare: Bool = false) -> Date? {
        guard let minutes = clock.minutes else { return now }
        func after(_ minutes: Int) -> Date? {
            calendar.nextDate(after: now, matching: DateComponents(hour: minutes / 60, minute: minutes % 60), matchingPolicy: .nextTime)
        }
        guard isBare, (60..<13 * 60).contains(minutes) else { return after(minutes) }
        // "at 5" is the next of 5 in the morning and 5 in the afternoon.
        return [after(minutes % 720), after(minutes % 720 + 720)].compactMap(\.self).min()
    }

    /// Today at this time, on the clock of `zone`.
    private func today(_ clock: Clock, in zone: TimeZone) -> Date? {
        guard let minutes = clock.minutes else { return now }
        var calendar = calendar
        calendar.timeZone = zone
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now)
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
            // Ends the next day where it would end before it starts.
            let length = (to - from + 1440) % 1440
            guard length > 0 else { return nil }
            let day = calendar.startOfDay(for: now)
            func text(_ minutes: Int) -> String { calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day).map { time($0) } ?? "" }
            return [Found(kind: .time, answer: LineDuration.text(TimeInterval(length * 60), numbers: numbers),
                          reading: "\(text(from)) to \(text(to))\(to < from ? " the next day" : "")")]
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
            guard let sign = rest.first, ["+", "-", "plus", "minus"].contains(sign), let length = LineDuration.read(rest.dropFirst()),
                  let start = today(clock, in: calendar.timeZone) else { return nil }
            let isPlus = sign == "+" || sign == "plus"
            return found(start, from: start, by: isPlus ? length : -length,
                         "\(LineDuration.text(length, numbers: numbers)) \(isPlus ? "after" : "before") \(clock.minutes == nil ? "now" : time(start))")
        }
        // "in 3 weeks" is a date. "in 20 min" is more likely a timer.
        if words[0] == "in", let length = LineDuration.read(words.dropFirst()), length.truncatingRemainder(dividingBy: 86_400) == 0 {
            return day(from: now, by: Int(length / 86_400), "\(count(Int(length / 86_400), "days")) from today")
        }
        guard let length = LineDuration.first(in: words) else { return nil }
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
           let length = LineDuration.read(rest[(sign + 1)...]), length.truncatingRemainder(dividingBy: 86_400) == 0 {
            let isPlus = ["+", "plus"].contains(rest[sign]), days = Int(length / 86_400)
            return day(from: start, by: isPlus ? days : -days, "\(count(days, "days")) \(isPlus ? "after" : "before") \(date(start))")
        }
        guard let day = date(Array(rest)),
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day else { return nil }
        let distance = switch days {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        case 2...: "In \(count(days, "days"))"
        default: "\(count(-days, "days")) ago"
        }
        return [Found(kind: .date, answer: date(day), reading: distance)]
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

    /// The day that all of `words` name. Without a year it is the next one, or the last one with `isPast`.
    /// Months are named or in the order of 2026-12-25, because 3/4 is a different day in different places.
    private func date(_ words: [String], isPast: Bool = false) -> Date? {
        let name = words.joined(separator: " "), today = calendar.startOfDay(for: now)
        switch name {
        case "today", "now": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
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
        }
        if let feast = Self.feasts[name] { return nearest(feast.month, feast.day, isPast: isPast) }
        guard (2...3).contains(words.count) else { return nil }
        let month = { (word: String) in (Self.months.firstIndex(of: word) ?? Self.longMonths.firstIndex(of: word) ?? (word == "sept" ? 8 : nil)).map { $0 + 1 } }
        let dayNumber = { (word: String) -> Int? in
            let digits = word.prefix(while: \.isDigit)
            return ["", "st", "nd", "rd", "th"].contains(word.dropFirst(digits.count)) && digits.count <= 2 ? Int(digits) : nil
        }
        let found = month(words[0]).flatMap { month in dayNumber(words[1]).map { (month, $0) } }
            ?? month(words[1]).flatMap { month in dayNumber(words[0]).map { (month, $0) } }
        guard let found else { return nil }
        if words.count == 2 { return nearest(found.0, found.1, isPast: isPast) }
        guard words[2].count == 4, words[2].allSatisfy(\.isDigit), let year = Int(words[2]) else { return nil }
        return day(year, found.0, found.1)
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
