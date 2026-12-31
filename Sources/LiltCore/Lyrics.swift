import Foundation

/// The words of a song with the moment each line is sung.
public struct SyncedLyrics: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        /// Seconds from the start of the song.
        public var time: TimeInterval
        /// Empty where the singer rests.
        public var text: String

        public init(time: TimeInterval, text: String) {
            self.time = time
            self.text = text
        }
    }

    /// In the order they are sung.
    public let lines: [Line]
    /// Longer than any song, and what one page can lay out at once.
    static let maximumLines = 600
    static let maximumLineLength = 200

    /// Reads the LRC format: `[01:02.34]words`, several times before one line's words, and `[offset:+250]`
    /// in milliseconds for the whole file. Other tags, such as the title, are left out. Nil without a single
    /// line that has words.
    public init?(lrc: String) {
        var offset = 0.0, found: [Line] = []
        for row in lrc.split(whereSeparator: \.isNewline) {
            var rest = row.drop { $0 == " " || $0 == "\t" }, times: [TimeInterval] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<end]
                if let time = Self.time(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:"), let shift = Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)), shift.isFinite {
                    offset = shift / 1000
                } else {
                    // Another tag, or words that begin with a bracket.
                    break
                }
                rest = rest[rest.index(after: end)...]
            }
            guard !times.isEmpty, found.count + times.count <= Self.maximumLines else { continue }
            // Some files time every word, as <01:02.34>. Lines are enough here.
            let text = rest.replacing(/<\d+:\d+(?:[.:]\d+)?>/, with: "").trimmingCharacters(in: .whitespaces).prefix(Self.maximumLineLength)
            found += times.map { Line(time: $0, text: String(text)) }
        }
        // A positive offset means that the words come sooner. Lines at one moment keep the file's order.
        let sorted = found.enumerated().map { ($0.offset, Line(time: max(0, $0.element.time - offset), text: $0.element.text)) }
            .sorted { ($0.1.time, $0.0) < ($1.1.time, $1.0) }.map(\.1)
        guard sorted.contains(where: { !$0.text.isEmpty }) else { return nil }
        lines = sorted
    }

    /// "1:02", "01:02.3", "01:02.345" or "01:02:34", as seconds.
    private static func time(_ tag: Substring) -> TimeInterval? {
        guard let match = tag.wholeMatch(of: /\s*(\d{1,3}):([0-5]?\d)(?:[.:](\d{1,3}))?\s*/), let minutes = Double(match.1),
              let seconds = Double(match.2) else { return nil }
        return minutes * 60 + seconds + (match.3.flatMap { Double("0.\($0)") } ?? 0)
    }

    /// The line that is sung at `position`, or nil before the first.
    public func index(at position: TimeInterval) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= position { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    /// A line lights up this much before it is sung, so that it is bright as the voice comes in.
    public static let lead: TimeInterval = 0.18

    /// Where `content` is in the words at `date`. A hair later than `turns`, so that rounding never leaves the
    /// line before lit until the next turn.
    public func index(of content: NowPlayingContent, at date: Date) -> Int? {
        index(at: content.position(at: date) + (content.isPlaying ? Self.lead + 0.005 : 0))
    }

    /// When each line's turn comes, past ones included. Nothing else needs to wake up: a paused song has no turns,
    /// and neither has one that stands still.
    public func turns(of content: NowPlayingContent) -> [Date] {
        guard content.isPlaying, content.rate > 0 else { return [] }
        return lines.map { content.elapsedAnchor.addingTimeInterval(($0.time - Self.lead - content.elapsed) / content.rate) }
    }
}

/// What to look up. Two reports of one song ask for the same thing, whatever its position.
public struct LyricsQuery: Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// Whole seconds.
    public var duration: Int?

    /// Nil when the player does not say who sings what, as for most videos in a browser.
    public init?(_ content: NowPlayingContent) {
        let title = Self.plain(content.title), artist = content.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        self.title = title
        self.artist = artist
        album = content.album.trimmingCharacters(in: .whitespacesAndNewlines)
        duration = content.duration.flatMap { $0 >= 1 && $0 < 36_000 ? Int($0.rounded()) : nil }
    }

    /// The title without what players add to it: "(Official Video)", "[Remastered 2011]", "- 2009 Remaster", "(feat. …)", "feat. …".
    static func plain(_ title: String) -> String {
        let extra = /(?i)\s*[\(\[][^\)\]]*\b(official|video|audio|lyrics?|visuali[sz]er|remaster(ed)?|feat\.?|ft\.?|with|hd|4k|mv)\b[^\)\]]*[\)\]]/
        let tail = /(?i)\s+-\s+(\d{4}\s+)?(digital\s+)?remaster(ed)?(\s+\d{4})?(\s+version)?\s*$/
        let guest = /(?i)\s+(feat|ft)\.\s+.+$/
        let plain = title.replacing(extra, with: "").replacing(tail, with: "").replacing(guest, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : plain
    }
}

/// What a lookup found.
public enum LyricsResult: Equatable, Sendable {
    case synced(SyncedLyrics)
    /// The words without their moments.
    case plain(String)
    case instrumental
    /// Nobody has written them down.
    case unknown
    /// There was no answer. Asking again may help.
    case failed
}

/// The part of the Now Playing page below the buttons that shows the words.
public enum LyricsDrawer: Equatable, Sendable {
    case closed
    /// Lilt has not been allowed to look words up yet.
    case asking
    case loading
    case showing(LyricsResult)

    public var isOpen: Bool { self != .closed }
}

/// Decides what the drawer shows and when to look words up: only while the page is on screen with the drawer
/// open, once for each song, and never without the user's permission. Pure; `LyricsSource` does the asking.
public struct LyricsSession: Equatable, Sendable {
    public enum Input: Equatable, Sendable {
        /// The button on the page.
        case toggled
        /// Whether Lilt may ask the lyrics server, from the drawer or from Settings.
        case allowed(Bool)
        /// Whether the page with the drawer is on screen: the island is open on it, and nothing covers it.
        case page(isSeen: Bool)
        case track(LyricsQuery?)
        case found(LyricsResult, for: LyricsQuery)
        case retry
    }

    public enum Action: Equatable, Sendable {
        case look(LyricsQuery)
        case cancel
    }

    private var isWanted = false
    private var isAllowed = false
    private var isSeen = false
    private var query: LyricsQuery?
    private var results: [LyricsQuery: LyricsResult] = [:]
    /// The song that is being looked up.
    private var looking: LyricsQuery?
    /// A song whose words are shown and may get better ones.
    private var improving: LyricsQuery?
    /// Songs of one evening. The words themselves are small, and older ones are in the files.
    private var order: [LyricsQuery] = []
    static let kept = 12

    public init() {}

    public var drawer: LyricsDrawer {
        guard isWanted else { return .closed }
        guard isAllowed else { return .asking }
        guard let query else { return .showing(.unknown) }
        return results[query].map { .showing($0) } ?? .loading
    }

    public mutating func handle(_ input: Input) -> [Action] {
        switch input {
        case .toggled: isWanted.toggle()
        case .allowed(let allowed): isAllowed = allowed
        case .page(let isSeen):
            guard isSeen != self.isSeen else { return [] }
            self.isSeen = isSeen
            guard isSeen, let query else { break }
            switch results[query] {
            // A lookup that failed is tried again the next time somebody looks.
            case .failed: results[query] = nil
            // The server may know the times too, and not have said so in time. Final words come from a file at once.
            case .plain: improving = query
            default: break
            }
        case .track(let query): self.query = query
        case .retry: if let query, results[query] == .failed { results[query] = nil }
        case .found(let result, let query):
            guard looking == query else { break }
            looking = nil
            if improving == query { improving = nil }
            // No better ones for now. That is no reason to take away the words that are there.
            if results[query] != nil, result == .failed || result == .unknown { break }
            results[query] = result
            order.removeAll { $0 == query }
            order.append(query)
            while order.count > Self.kept { results[order.removeFirst()] = nil }
        }
        let wanted = isWanted && isAllowed && isSeen ? query.flatMap { results[$0] == nil || improving == $0 ? $0 : nil } : nil
        guard wanted != looking else { return [] }
        let stops: [Action] = looking == nil ? [] : [.cancel]
        looking = wanted
        return stops + (wanted.map { [.look($0)] } ?? [])
    }
}

/// One record of the lyrics server, which speaks the API of lrclib.net.
public struct LyricsRecord: Codable, Equatable, Sendable {
    public var trackName: String?
    public var artistName: String?
    public var duration: Double?
    public var instrumental: Bool?
    public var plainLyrics: String?
    public var syncedLyrics: String?

    public var result: LyricsResult {
        if instrumental == true { return .instrumental }
        if let synced = syncedLyrics.flatMap(SyncedLyrics.init(lrc:)) { return .synced(synced) }
        guard let words = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return .unknown }
        return .plain(String(words.prefix(20_000)))
    }

    /// The record of a search that is this song: within 3 s as long as it, rather one with times, and of those the
    /// one whose length is nearest, since the times of another cut drift. Without a length the first one is as good
    /// a guess as any.
    public static func best(of records: [LyricsRecord], for song: LyricsQuery) -> LyricsRecord? {
        func distance(_ record: LyricsRecord) -> Double {
            guard let duration = song.duration else { return 0 }
            return record.duration.map { abs($0 - Double(duration)) } ?? .infinity
        }
        // `min(by:)` gives the first of equal ones.
        let fitting = records.filter { $0.isOf(song) && $0.result != .unknown && distance($0) <= 3 }
        let synced = fitting.filter { if case .synced = $0.result { true } else { false } }
        return (synced.isEmpty ? fitting : synced).min { distance($0) < distance($1) }
    }

    /// A search also finds songs whose title or artist only has some of these words in it. The title has to be the
    /// same but for case, accents and signs. Of several artists, the player or the record may name fewer.
    private func isOf(_ song: LyricsQuery) -> Bool {
        guard let trackName, let artistName, Self.key(LyricsQuery.plain(trackName)) == Self.key(song.title) else { return false }
        if Self.key(artistName) == Self.key(song.artist) { return true }
        let named = Self.artists(artistName), asked = Self.artists(song.artist)
        return !named.isEmpty && !asked.isEmpty && (named.isSubset(of: asked) || asked.isSubset(of: named))
    }

    /// A name that is all signs keeps them.
    private static func key(_ name: some StringProtocol) -> String {
        let plain = name.replacingOccurrences(of: "&", with: " and ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let letters = plain.filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? plain.trimmingCharacters(in: .whitespacesAndNewlines) : letters
    }

    /// The names in "A, B & C", "A feat. B" or "A x B". A band with such a word in its name comes apart as well, in
    /// both that are compared.
    private static func artists(_ names: String) -> Set<String> {
        Set(names.split(separator: /(?i)\s*[,;&+×]\s*|\s+(?:\/|feat\.?|ft\.?|featuring|with|and|x|vs\.?)\s+/)
            .map { key($0.replacing(/(?i)^\s*the\s+/, with: "")) })
    }
}

extension LyricsQuery {
    /// The one record of this very recording.
    public func recordURL(on server: URL) -> URL? {
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        // The server takes up to an hour.
        if let duration, duration <= 3600 { items.append(URLQueryItem(name: "duration", value: String(duration))) }
        return Self.url(server, "api/get", items)
    }

    /// Records of songs with these words in the title and the artist's name.
    public func searchURL(on server: URL) -> URL? {
        Self.url(server, "api/search", [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)])
    }

    private static func url(_ server: URL, _ path: String, _ items: [URLQueryItem]) -> URL? {
        guard var parts = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems = items
        // A plus is a space to many servers, and URLComponents leaves it as it is.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    /// Names the song's file in the cache.
    public var key: String { [title, artist, album, duration.map(String.init) ?? ""].joined(separator: "\u{1F}").lowercased() }
}
