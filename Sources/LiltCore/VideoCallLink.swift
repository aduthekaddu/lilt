import Foundation

/// A link that joins a video call, found in a calendar event.
public struct VideoCallLink: Equatable, Sendable {
    public enum Provider: String, Sendable, CaseIterable {
        case zoom, googleMeet, teams, webex, faceTime

        public var name: String {
            switch self {
            case .zoom: "Zoom"
            case .googleMeet: "Google Meet"
            case .teams: "Microsoft Teams"
            case .webex: "Webex"
            case .faceTime: "FaceTime"
            }
        }
    }

    public let provider: Provider
    public let url: URL

    public init(provider: Provider, url: URL) {
        self.provider = provider
        self.url = url
    }

    /// The first call link in `texts`, searched in order (an event's URL, then its location, then
    /// its notes), and within each text in reading order. Links may sit anywhere inside the text,
    /// with or without a scheme, and wrapped in Outlook's Safe Links.
    public static func find(in texts: [String?]) -> VideoCallLink? {
        for case let text? in texts {
            for candidate in candidates(in: text) {
                if let link = link(for: candidate) { return link }
            }
        }
        return nil
    }

    /// The call link `text` names, if it is one. Ordinary pages on the same sites (pricing,
    /// support, a calendar) do not count; only paths that join a meeting do.
    public static func link(for text: String) -> VideoCallLink? {
        var text = text
        if text.range(of: #"^[a-z][a-z0-9+.\-]*:/"#, options: [.regularExpression, .caseInsensitive]) == nil {
            text = "https://" + text
        }
        guard let components = URLComponents(string: text), let url = components.url,
              let scheme = components.scheme?.lowercased() else { return nil }
        let path = components.path.lowercased()
        switch scheme {
        case "zoommtg", "zoomus": return VideoCallLink(provider: .zoom, url: url)
        // The app's scheme also opens chats, channels and files; only a meeting joins a call.
        case "msteams": return isTeamsMeeting(path) ? VideoCallLink(provider: .teams, url: url) : nil
        case "facetime", "facetime-audio": return VideoCallLink(provider: .faceTime, url: url)
        case "http", "https": break
        default: return nil
        }
        guard let host = components.host?.lowercased() else { return nil }
        func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

        if on("safelinks.protection.outlook.com"),
           let inner = components.queryItems?.first(where: { $0.name == "url" })?.value {
            return link(for: inner)
        }
        if on("zoom.us") || on("zoomgov.com") {
            let joins = ["/j/", "/my/", "/w/", "/s/", "/wc/join/"].contains(where: path.hasPrefix)
            return joins ? VideoCallLink(provider: .zoom, url: url) : nil
        }
        if host == "meet.google.com" {
            let code = path.range(of: #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}(/|$)"#, options: .regularExpression) != nil
            return code || path.hasPrefix("/lookup/") ? VideoCallLink(provider: .googleMeet, url: url) : nil
        }
        if host == "teams.microsoft.com" || host == "teams.live.com" {
            return isTeamsMeeting(path) ? VideoCallLink(provider: .teams, url: url) : nil
        }
        if on("webex.com") {
            let joins = ["/meet/", "/join/", "/j.php", "/wbxmjs/"].contains(where: path.contains)
            return joins ? VideoCallLink(provider: .webex, url: url) : nil
        }
        if host == "facetime.apple.com" {
            return path.hasPrefix("/join") ? VideoCallLink(provider: .faceTime, url: url) : nil
        }
        return nil
    }

    /// A Teams meeting: the classic join path, or the shorter meeting-ID link Teams now sends
    /// (`/meet/<id>`). Chats (`/l/chat/`), channels, teams and files are not calls.
    private static func isTeamsMeeting(_ path: String) -> Bool {
        path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")
    }

    /// Everything in `text` that looks like a URL: anything with a scheme, and bare addresses on
    /// the call providers' domains.
    static func candidates(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { trimmed(String(text[$0])) }
        }
    }

    private static let pattern: NSRegularExpression = {
        let stop = #"[^\s<>"'()\[\]{}]"#
        // Teams writes its app links with one slash ("msteams:/l/meetup-join/…").
        let schemed = #"(?:[a-z][a-z0-9+.\-]*://|msteams:/)"# + stop + "+"
        let bare = #"(?<![\w.@/\-])(?:[a-z0-9\-]+\.)*(?:zoom\.us|zoomgov\.com|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|facetime\.apple\.com)/"#
            + stop + "*"
        // The pattern is a constant; a failure here is a programming error caught by the tests.
        return try! NSRegularExpression(pattern: "(?:\(schemed))|(?:\(bare))", options: [.caseInsensitive])
    }()

    /// Drops punctuation that ends a sentence rather than the link.
    private static func trimmed(_ candidate: String) -> String {
        var text = candidate
        while let last = text.last, ".,;:!?".contains(last) { text.removeLast() }
        return text
    }
}
