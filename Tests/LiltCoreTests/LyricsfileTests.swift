import Foundation
import Testing
@testable import LiltCore

@Suite("Words with a time each")
struct LyricsfileTests {
    /// As lrclib.net sends it, with both of the ways it quotes.
    private static let file = """
    version: '1.0'
    metadata:
      title: A made-up song
      artist: Somebody
      duration_ms: 60000
    lines:
    - text: The kettle hums
      start_ms: 5500
      end_ms: 7000
      words:
      - text: 'The '
        start_ms: 5500
        end_ms: 5900
      - text: "kettle "
        start_ms: 5900
        end_ms: 6400
      - text: hums
        start_ms: 6600
        end_ms: 7000
    - text: "nobody's \\"home\\""
      start_ms: 12000
      end_ms: 13000
      words:
      - text: 'nobody''s '
        start_ms: 12000
        end_ms: 12500
      - text: "\\"home\\""
        start_ms: 12500
        end_ms: 13000
    plain: |-
      lines:
      - text: not a line
    """

    private func lyrics(_ file: String = Self.file) throws -> SyncedLyrics { try #require(SyncedLyrics(lyricsfile: file)) }
    private func changed(_ old: String, _ new: String) -> String {
        #expect(Self.file.contains(old))
        return Self.file.replacingOccurrences(of: old, with: new)
    }

    @Test func eachWordHasItsMoment() throws {
        let lines = try lyrics().lines
        #expect(lines.map(\.text) == ["The kettle hums", "", "nobody's \"home\""])
        // The voice rests between "kettle" and "hums".
        #expect(lines[0].cues == [.init(time: 5.5, characters: 0), .init(time: 5.9, characters: 3), .init(time: 6.4, characters: 10),
                                  .init(time: 6.6, characters: 11), .init(time: 7, characters: 15)])
        #expect(lines[2].cues.map(\.characters) == [0, 8, 15])
    }

    /// The end of a line is known, so a pause of the singer is one, without an empty line in the file.
    @Test func aPauseIsARest() throws {
        let lyrics = try lyrics()
        #expect(lyrics.rest(at: 1) == 7...12)
        #expect(lyrics.rest(at: nil) == 0...5.5)
        // Another voice still sings, or the breath is short.
        #expect(try self.lyrics(changed("end_ms: 7000\n  words", "end_ms: 9000\n  words")).lines.count == 2)
    }

    @Test func theWordsMayBeSetInFurther() throws {
        let set = Self.file.replacing(/(?m)^(- text|  )/) { "  \($0.output.1)" }
        #expect(try lyrics(set).lines == lyrics().lines)
        #expect(try lyrics(Self.file.replacingOccurrences(of: "\n", with: "\r\n")).lines == lyrics().lines)
    }

    /// The line is there with its own time when its words make no sense.
    @Test(arguments: [("text: hums\n    start_ms: 6600", "text: sings\n    start_ms: 6600"), ("start_ms: 6600", "start_ms: 5600"), ("  - text: \"kettle \"", "  - text: \"\\tkettles \"")])
    func wordsThatDoNotFitAreLeftOut(old: String, new: String) throws {
        let line = try lyrics(changed(old, new)).lines[0]
        #expect(line.text == "The kettle hums")
        #expect(line.time == 5.5)
        #expect(line.cues.isEmpty)
    }

    @Test func aWordWithoutAnEndLastsUntilTheNext() throws {
        let line = try lyrics(Self.file.replacing(/\n {4}end_ms: \d+/, with: "")).lines[0]
        #expect(line.cues.map(\.time) == [5.5, 5.9, 6.6, 7])
    }

    @Test func aWordThatRunsIntoTheNextEndsThere() throws {
        #expect(try lyrics(changed("end_ms: 6400", "end_ms: 6900")).lines[0].cues.map(\.time) == [5.5, 5.9, 6.6, 7])
    }

    /// YAML can say the same in many ways. Lilt reads one, and leaves every other file to the times of its lines.
    @Test(arguments: [
        ("version: '1.0'", "version: '2.0'"), ("version: '1.0'\n", ""), ("  duration_ms: 60000", "  offset_ms: -20"), ("- text: The kettle hums", "- text: >-\n    The kettle hums"),
        ("- text: The kettle hums", "- text: The kettle\n    hums"), ("- text: The kettle hums", "- {text: The kettle hums, start_ms: 5500}\n- text: x"),
        ("  start_ms: 5500\n  end_ms: 7000", "  end_ms: 7000"), ("start_ms: 5900", "start_ms: soon"), ("start_ms: 5500", "start_ms: -5500"), ("- text: The", "- text: &a The"),
        ("  words:\n  - text: 'The '", "  translations:\n  - text: 'The '"), ("lines:\n- text: The", "lines: []\nother:\n- text: The"), ("\"kettle \"", "\"kettle"),
    ])
    func anotherFileIsLeftAlone(old: String, new: String) {
        #expect(SyncedLyrics(lyricsfile: changed(old, new)) == nil)
    }

    @Test(arguments: ["", "lines:", "version: '1.0'\nlines:\n- text: ' '\n  start_ms: 1", "[00:01.00]words", "\u{0}", "- \n-", "lines:\n  - "])
    func noFileAtAll(_ text: String) { #expect(SyncedLyrics(lyricsfile: text) == nil) }

    @Test func aHugeFileIsCut() throws {
        let file = "version: '1.0'\nlines:\n" + (0..<5000).map { "- text: \(String(repeating: "x", count: 500))\n  start_ms: \($0)\n" }.joined()
        #expect(try lyrics(file).lines.count == SyncedLyrics.maximumLines)
        #expect(try lyrics(file).lines[0].text.count == SyncedLyrics.maximumLineLength)
    }

    @Test func aRecordWithWordTimesUsesThem() throws {
        let line = "[00:05.50]The kettle hums"
        func cues(_ record: LyricsRecord) -> Int? { if case .synced(let lyrics) = record.result { lyrics.lines[0].cues.count } else { nil } }
        #expect(cues(LyricsRecord(syncedLyrics: line, hasWordSync: true, lyricsfile: Self.file)) == 5)
        #expect(cues(LyricsRecord(syncedLyrics: line, hasWordSync: true, lyricsfile: "version: '3.0'")) == 0)
        #expect(cues(LyricsRecord(syncedLyrics: line, hasWordSync: false, lyricsfile: Self.file)) == 0)
    }

    /// Of two records that are as long to the second, the one with word times.
    @Test func aSearchPrefersWordTimes() throws {
        let song = try #require(LyricsQuery(NowPlayingContent(title: "Kettle", artist: "Émile", isPlaying: true, duration: 201, elapsedAnchor: .now)))
        func record(_ duration: Double, words: Bool) -> LyricsRecord {
            LyricsRecord(trackName: "Kettle", artistName: "Émile", duration: duration, syncedLyrics: "[00:05.50]The kettle hums", hasWordSync: words, lyricsfile: Self.file)
        }
        let exact = record(201, words: false), near = record(201.4, words: true), other = record(203, words: true)
        #expect(LyricsRecord.best(of: [exact, near, other], for: song) == near)
        #expect(LyricsRecord.best(of: [exact, other], for: song) == exact)
    }
}
