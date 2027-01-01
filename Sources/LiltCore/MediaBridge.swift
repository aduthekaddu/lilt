import Foundation

/// One item a player reports, as LiltMediaBridge passes it on. Players report odd numbers (a live
/// stream's duration is infinite, broken metadata is anything), and JSON has no way to write one
/// that is not finite. Such a number counts as not reported.
public struct PlayerReport: Equatable, Sendable {
    public let playing: Bool
    public let bundle: String?
    public let title: String
    public let artist: String
    public let album: String
    /// Nil for a live stream.
    public let duration: Double?
    public let elapsed: Double
    public let timestamp: Double
    public let rate: Double
    public let artworkID: String?

    /// `now` stands in for a missing `timestamp`. Both are seconds since 1970.
    public init(playing: Bool, bundle: String?, title: String, artist: String, album: String,
                duration: Double?, elapsed: Double?, timestamp: Double?, rate: Double?, artworkID: String?, now: Double) {
        self.playing = playing
        self.bundle = bundle
        self.title = title
        self.artist = artist
        self.album = album
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        self.duration = finite(duration).flatMap { $0 > 0 ? $0 : nil }
        self.elapsed = finite(elapsed) ?? 0
        self.timestamp = finite(timestamp) ?? now
        self.rate = playing ? max(finite(rate) ?? 1, 0) : 0
        self.artworkID = artworkID
    }

    /// Same player and the same item. The playhead is decided separately.
    public func sameItem(as other: PlayerReport) -> Bool {
        bundle == other.bundle && title == other.title && artist == other.artist
            && album == other.album && duration == other.duration && artworkID == other.artworkID
    }

    public var sample: PlayheadSample {
        PlayheadSample(playing: playing, elapsed: elapsed, timestamp: timestamp, rate: rate)
    }
}

/// What LiltMediaBridge tells Lilt, one JSON object per line.
public enum MediaBridgeMessage: Equatable, Sendable {
    case hello
    /// The answer to "ping".
    case pong
    /// No player has an item.
    case empty
    /// `artwork` is the cover as base64, sent when the item's artwork is not the one sent last.
    case state(PlayerReport, artwork: String?)

    /// The whole line with its newline, ready for one write.
    public func line() throws -> Data {
        let object = switch self {
        case .hello: Object(type: "hello", version: 1)
        case .pong: Object(type: "pong")
        case .empty: Object(type: "empty")
        case .state(let report, let artwork):
            Object(type: "state", playing: report.playing, bundle: report.bundle, title: report.title,
                   artist: report.artist, album: report.album, duration: report.duration, elapsed: report.elapsed,
                   timestamp: report.timestamp, rate: report.rate, artworkId: report.artworkID, artwork: artwork)
        }
        // JSONSerialization raises an Objective-C exception for a number it cannot write, and
        // Swift cannot catch that. JSONEncoder throws.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(object) + [0x0A]
    }

    /// The object on the line. A nil field is left out.
    private struct Object: Encodable {
        var type: String
        var version: Int?
        var playing: Bool?
        var bundle: String?
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double?
        var elapsed: Double?
        var timestamp: Double?
        var rate: Double?
        var artworkId: String?
        var artwork: String?
    }
}

/// Cuts a stream of bytes into lines. A line longer than `limit` is dropped whole, so a sender
/// that never ends its line cannot fill the memory.
public struct LineSplitter {
    private let limit: Int
    private(set) var pending = Data()
    /// The line arriving now is already past the limit, and what was read of it is gone.
    private var isDropping = false

    public init(limit: Int) {
        self.limit = limit
    }

    /// The lines `chunk` completes, without their newlines.
    public mutating func append(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending.subdata(in: pending.startIndex..<newline)
            pending.removeSubrange(pending.startIndex...newline)
            if !isDropping, line.count <= limit { lines.append(line) }
            isDropping = false
        }
        if pending.count > limit {
            pending.removeAll()
            isDropping = true
        }
        return lines
    }
}
