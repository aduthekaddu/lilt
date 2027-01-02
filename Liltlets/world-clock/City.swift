import Foundation

/// A city on the list, and where its clock is.
struct City: Codable, Equatable {
    var name: String
    var zone: String

    var timeZone: TimeZone { TimeZone(identifier: zone) ?? .gmt }

    /// The one that a time zone is named after. macOS keeps some of the older names.
    static func named(after zone: String) -> City {
        let last = zone.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone
        return City(name: newNames[last] ?? last, zone: zone)
    }

    private static let newNames = ["Calcutta": "Kolkata", "Saigon": "Ho Chi Minh City", "Ho Chi Minh": "Ho Chi Minh City", "Katmandu": "Kathmandu", "Rangoon": "Yangon", "Kiev": "Kyiv", "Sao Paulo": "São Paulo", "Bogota": "Bogotá", "GMT": "Greenwich"]

    /// The city that somebody means. A whole name counts more than the start of one.
    static func find(_ words: String) -> City? {
        let words = plain(words)
        guard !words.isEmpty else { return nil }
        return all.first { plain($0.name) == words } ?? (words.count > 2 ? all.first { plain($0.name).hasPrefix(words) } : nil)
    }

    private static func plain(_ words: String) -> String {
        words.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")).split { !($0.isLetter || $0.isNumber) }.joined(separator: " ")
    }

    /// Many people live in a city that no time zone is named after. The larger of two that start alike comes first.
    private static let all: [City] = others.flatMap { zone, names in names.map { City(name: $0, zone: zone) } }
        + TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") && !$0.hasPrefix("Etc/") }.map { named(after: $0) }

    private static let others: KeyValuePairs = [
        "America/Los_Angeles": ["San Francisco", "San Diego", "San Jose", "Seattle", "Portland", "Las Vegas", "Sacramento"],
        "America/New_York": ["Boston", "Washington", "Washington DC", "Miami", "Atlanta", "Philadelphia", "Pittsburgh", "Orlando"],
        "America/Chicago": ["Austin", "Dallas", "Houston", "New Orleans", "Minneapolis", "Nashville", "St Louis"],
        "America/Denver": ["Salt Lake City"],
        "America/Toronto": ["Montreal", "Ottawa", "Québec"],
        "America/Edmonton": ["Calgary"],
        "America/Sao_Paulo": ["Rio de Janeiro", "Brasília"],
        "Asia/Kolkata": ["Bengaluru", "Bangalore", "Mumbai", "Delhi", "New Delhi", "Chennai", "Hyderabad", "Pune", "Ahmedabad", "Jaipur", "Kochi", "Lucknow", "Goa", "Kolkata"],
        "Asia/Shanghai": ["Beijing", "Shenzhen", "Guangzhou", "Chengdu"],
        "Asia/Tokyo": ["Osaka", "Kyoto"],
        "Asia/Seoul": ["Busan"],
        "Asia/Dubai": ["Abu Dhabi"],
        "Asia/Qatar": ["Doha"],
        "Asia/Karachi": ["Islamabad", "Lahore"],
        "Asia/Jerusalem": ["Tel Aviv"],
        "Asia/Bangkok": ["Hanoi", "Phuket"],
        "Asia/Makassar": ["Bali", "Denpasar"],
        "Europe/London": ["Manchester", "Edinburgh", "Glasgow", "Birmingham", "Bristol", "Cambridge", "Oxford"],
        "Europe/Berlin": ["Munich", "München", "Hamburg", "Frankfurt", "Cologne", "Köln", "Stuttgart"],
        "Europe/Paris": ["Lyon", "Marseille", "Nice"],
        "Europe/Rome": ["Milan", "Florence", "Venice", "Naples", "Turin"],
        "Europe/Madrid": ["Barcelona", "Valencia", "Seville"],
        "Europe/Zurich": ["Geneva", "Basel", "Bern"],
        "Europe/Amsterdam": ["Rotterdam", "The Hague", "Utrecht"],
        "Europe/Brussels": ["Antwerp"],
        "Europe/Lisbon": ["Porto"],
        "Europe/Warsaw": ["Kraków"],
        "Europe/Stockholm": ["Gothenburg"],
        "Europe/Istanbul": ["Ankara"],
        "Africa/Johannesburg": ["Cape Town", "Durban", "Pretoria"],
        "Australia/Sydney": ["Canberra"],
        "Pacific/Auckland": ["Wellington"],
        "Pacific/Honolulu": ["Hawaii"],
    ]
}
