import Foundation
import LiltletKit

/// The cities, the hour that is looked at, and the card they make.
struct WorldClock {
    static let mostCities = 8
    /// As many as there is room for with the day beside each.
    private static let roomy = 4

    var cities: [City]
    /// Hours from now.
    var shift = 0.0
    var now: Date
    let home: TimeZone
    let locale: Locale
    let uses24Hours: Bool

    /// What somebody has who chose none yet: one each to the west, in Europe and to the east, without the one they are in.
    static func firstCities(for home: TimeZone) -> [City] {
        ["San Francisco", "London", "Tokyo"].compactMap(City.find).filter { $0.timeZone.secondsFromGMT() != home.secondsFromGMT() }
    }

    private var moment: Date { now + shift * 3600 }

    // MARK: - What happens

    /// What is wrong with the words, or nil when the city is there now.
    mutating func add(_ words: String) -> String? {
        guard let city = City.find(words) else { return "No such city here" }
        guard !cities.contains(where: { $0.name == city.name }) else { return "\(city.name) is there already" }
        guard cities.count < Self.mostCities else { return "\(Self.mostCities) cities are the most" }
        cities.append(city)
        return nil
    }

    mutating func press(_ id: String) {
        switch id {
        case "earlier": shift -= 1
        case "later": shift += 1
        case "now": shift = 0
        case "best": if let best = bestTime { shift = best.timeIntervalSince(now) / 3600 }
        default: if id.hasPrefix("remove:") { cities.removeAll { $0.name == id.dropFirst("remove:".count) } }
        }
    }

    // MARK: - A good hour

    /// How good an hour is to reach somebody: none at night, better through the morning, best at work, and less so as the evening goes on.
    static func welcome(_ hour: Double) -> Double {
        func rise(_ from: Double, _ to: Double) -> Double {
            let share = min(1, max(0, (hour - from) / (to - from)))
            return share * share * (3 - 2 * share)
        }
        return min(rise(6.5, 9.5), 1 - rise(17.5, 22.5))
    }

    private func hour(of date: Date, in zone: TimeZone) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }

    /// The same for each, at home first.
    private func welcomes(at date: Date) -> [Double] { ([home] + cities.map(\.timeZone)).map { Self.welcome(hour(of: date, in: $0)) } }

    private func welcome(at date: Date) -> Double {
        let all = welcomes(at: date)
        // Nobody is to be woken, so the one for whom it is worst counts most.
        return (all.reduce(0, +) / Double(all.count) * (0.45 + 0.55 * (all.min() ?? 0)) * 1000).rounded() / 1000
    }

    /// Around the world there is often no hour at which all are awake, and then this says how many are.
    private func words(forBest best: Date?) -> String {
        let all = welcomes(at: best ?? now), awake = all.filter { $0 > 0.05 }.count
        return (best.map { "Best \(time($0, in: home))" } ?? "Best now") + (awake == all.count ? "" : ", \(awake) of \(all.count) awake")
    }

    /// The day that is looked at, at home, as its half hours.
    private var day: [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = home
        let start = calendar.startOfDay(for: moment)
        return (0...48).map { start + Double($0) * 1800 }
    }

    /// The start of the best half hours from now on, within a day. Nil when it is now, or when there is nobody else.
    var bestTime: Date? {
        guard !cities.isEmpty else { return nil }
        let first = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 1800).rounded(.up) * 1800)
        let steps = (0..<48).map { first + Double($0) * 1800 }, scores = steps.map { welcome(at: $0) }, most = scores.max() ?? 0
        guard most > welcome(at: now), let index = scores.firstIndex(of: most) else { return nil }
        return steps[index]
    }

    // MARK: - The card

    private func time(_ date: Date, in zone: TimeZone) -> String {
        let format = DateFormatter()
        (format.locale, format.timeZone) = (locale, zone)
        format.dateFormat = uses24Hours ? "HH:mm" : "h:mm a"
        return format.string(from: date)
    }

    private func words(_ format: String, _ date: Date) -> String {
        let formatter = DateFormatter()
        (formatter.locale, formatter.timeZone) = (locale, home)
        formatter.setLocalizedDateFormatFromTemplate(format)
        return formatter.string(from: date)
    }

    /// "Tomorrow, +9:00" from home.
    private func detail(_ city: City) -> String {
        let offset = city.timeZone.secondsFromGMT(for: moment) - home.secondsFromGMT(for: moment)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = home
        let here = calendar.dateComponents([.year, .month, .day], from: moment)
        calendar.timeZone = city.timeZone
        let there = calendar.dateComponents([.year, .month, .day], from: moment)
        let day = here == there ? nil : offset > 0 ? "Tomorrow" : "Yesterday"
        let hours = abs(offset) / 3600, minutes = abs(offset) / 60 % 60
        let apart = offset == 0 ? "Same time" : "\(offset > 0 ? "+" : "−")\(hours):\(minutes < 10 ? "0" : "")\(minutes)"
        return [day, apart].compactMap { $0 }.joined(separator: ", ")
    }

    private static func sky(_ hour: Double) -> (symbol: String, accent: String) {
        switch hour {
        case 5..<8: ("sunrise.fill", "#FFB36B")
        case 8..<17: ("sun.max.fill", "#FFD75E")
        case 17..<21: ("sunset.fill", "#FF8F70")
        default: ("moon.stars.fill", "#8E9BFF")
        }
    }

    private func row(_ city: City, isNarrow: Bool) -> LiltletRow {
        let sky = Self.sky(hour(of: moment, in: city.timeZone))
        return LiltletRow(title: city.name, detail: isNarrow ? nil : detail(city), value: time(moment, in: city.timeZone), symbol: sky.symbol, accent: sky.accent,
                          action: LiltletButton("Remove", id: "remove:\(city.name)", symbol: "xmark"))
    }

    var card: LiltletCard {
        let best = bestTime, day = day, scores = day.map { welcome(at: $0) }, hours = Int(shift.rounded())
        let away = shift == 0 ? "" : abs(shift) < 1 ? ", soon" : ", \(abs(hours)) \(abs(hours) == 1 ? "hour" : "hours") \(shift > 0 ? "from now" : "ago")"
        var body: [LiltletBlock] = []
        if !cities.isEmpty {
            body.append(.chart(LiltletChart(values: scores, low: (scores.min() ?? 0) * 0.75, label: "A good hour to talk", text: words(forBest: best),
                                            marks: [0, 12, 24, 36, 48].map { time(day[$0], in: home).replacingOccurrences(of: ":00", with: "") },
                                            marker: moment.timeIntervalSince(day[0]) / 86_400)))
        }
        if cities.count <= Self.roomy {
            if !cities.isEmpty { body.append(.rows(cities.map { row($0, isNarrow: false) })) }
        } else {
            // Down the left side first, as in a newspaper.
            let left = (cities.count + 1) / 2
            body.append(.rows(cities[..<left].map { row($0, isNarrow: true) }).half())
            body.append(.rows(cities[left...].map { row($0, isNarrow: true) }).half())
        }
        let middle = shift == 0 && best != nil ? LiltletButton("Best", id: "best") : LiltletButton("Now", id: "now")
        if !cities.isEmpty { body.append(.buttons([LiltletButton("−1 h", id: "earlier"), middle, LiltletButton("+1 h", id: "later")]).half()) }
        body.append(LiltletBlock(.input(LiltletInput(id: "city", placeholder: "Add a city")), isHalf: !cities.isEmpty))
        return LiltletCard(title: City.named(after: home.identifier).name, subtitle: words("EEEEdMMMM", moment) + away, value: time(moment, in: home), body: body)
    }
}
