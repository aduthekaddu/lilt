import Foundation
import Testing
@testable import LiltCore

@Suite("Media bridge messages")
struct MediaBridgeMessageTests {
    private let now = 1_800_000_000.0

    private func report(playing: Bool = true, title: String = "Radio", duration: Double? = 214, elapsed: Double? = 12,
                        timestamp: Double? = 1_799_999_990, rate: Double? = 1) -> PlayerReport {
        PlayerReport(playing: playing, bundle: "com.example.player", title: title, artist: "The Dampers", album: "Live",
                     duration: duration, elapsed: elapsed, timestamp: timestamp, rate: rate, artworkID: "cover", now: now)
    }

    /// What the reader finds in the line.
    private func fields(_ message: MediaBridgeMessage) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: message.line()) as? [String: Any])
    }

    @Test func aReportArrivesAsItWasMade() throws {
        let sent = try fields(.state(report(), artwork: "aGk="))
        #expect(sent as NSDictionary == [
            "type": "state", "playing": true, "bundle": "com.example.player", "title": "Radio", "artist": "The Dampers",
            "album": "Live", "duration": 214, "elapsed": 12, "timestamp": 1_799_999_990, "rate": 1,
            "artworkId": "cover", "artwork": "aGk=",
        ] as NSDictionary)
        #expect(try fields(.hello) as NSDictionary == ["type": "hello", "version": 1] as NSDictionary)
        #expect(try fields(.empty) as NSDictionary == ["type": "empty"] as NSDictionary)
    }

    @Test func aLiveStreamIsSentWithoutADuration() throws {
        for endless in [Double.infinity, .nan, -.infinity, 0, -1] {
            let sent = try fields(.state(report(duration: endless), artwork: nil))
            #expect(sent["title"] as? String == "Radio", "\(endless)")
            #expect(sent["duration"] == nil, "\(endless)")
            #expect(sent["elapsed"] as? Double == 12, "\(endless)")
        }
    }

    @Test func aNumberThatIsNotFiniteCountsAsNotReported() throws {
        for odd in [Double.infinity, -.infinity, .nan, nil] {
            let playing = try fields(.state(report(elapsed: odd, timestamp: odd, rate: odd), artwork: nil))
            #expect(playing["elapsed"] as? Double == 0)
            #expect(playing["timestamp"] as? Double == now)
            #expect(playing["rate"] as? Double == 1)
            let paused = try fields(.state(report(playing: false, elapsed: odd, timestamp: odd, rate: odd), artwork: nil))
            #expect(paused["rate"] as? Double == 0)
        }
    }

    @Test func everyMessageIsOneLine() throws {
        let broken = String(utf16CodeUnits: [0x41, 0xD800, 0x42], count: 3)
        for title in ["Two\nlines\r\n", "\u{2028}", broken, String(repeating: "long ", count: 50_000)] {
            let line = try MediaBridgeMessage.state(report(title: title), artwork: nil).line()
            #expect(line.firstIndex(of: 0x0A) == line.count - 1)
            #expect(try fields(.state(report(title: title), artwork: nil))["title"] as? String == title)
        }
    }
}

@Suite("Line splitter")
struct LineSplitterTests {
    private func split(_ text: String, every size: Int, limit: Int = 32) -> [String] {
        var splitter = LineSplitter(limit: limit)
        let bytes = Data(text.utf8)
        var lines: [String] = []
        for start in stride(from: 0, to: bytes.count, by: size) {
            lines += splitter.append(bytes[start..<min(start + size, bytes.count)]).map { String(decoding: $0, as: UTF8.self) }
            #expect(splitter.pending.count <= limit)
        }
        return lines
    }

    @Test func linesComeOutHoweverTheBytesArrive() {
        let text = "{\"cmd\":\"next\"}\n\n{\"cmd\":\"café\"}\nunfinished"
        for size in 1...text.utf8.count {
            #expect(split(text, every: size) == ["{\"cmd\":\"next\"}", "", "{\"cmd\":\"café\"}"], "\(size) bytes at a time")
        }
    }

    @Test func aLinePastTheLimitIsDroppedAndTheNextIsKept() {
        // The end of the long line would read as a command of its own.
        let text = "first\n" + String(repeating: "x", count: 100) + "\nnext\n" + String(repeating: "y", count: 100)
        for size in 1...text.utf8.count {
            #expect(split(text, every: size) == ["first", "next"], "\(size) bytes at a time")
        }
    }
}
