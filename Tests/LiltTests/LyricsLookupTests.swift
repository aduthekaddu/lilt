import Foundation
import Testing
@testable import Lilt
import LiltCore

/// A lyrics server that answers from a list, and what it was asked.
private actor FakeServer {
    private var answers: [String: (status: Int, body: String)]
    private(set) var asked: [String] = []

    init(_ answers: [String: (Int, String)]) { self.answers = answers }

    func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        let path = request.url!.lastPathComponent
        asked.append(path)
        guard let answer = answers[path] else { throw URLError(.notConnectedToInternet) }
        return (Data(answer.body.utf8), HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!)
    }

    func set(_ path: String, _ status: Int, _ body: String) { answers[path] = (status, body) }
}

@Suite("Looking up lyrics")
struct LyricsLookupTests {
    private static let synced = #"{"trackName":"Kettle","artistName":"Somebody","duration":200,"instrumental":false,"plainLyrics":"The kettle hums","syncedLyrics":"[00:01.00]The kettle hums","id":7}"#
    private static let plain = #"{"trackName":"Kettle","artistName":"Somebody","duration":200,"instrumental":false,"plainLyrics":"The kettle hums","syncedLyrics":null}"#
    private let song = LyricsQuery(NowPlayingContent(title: "Kettle", artist: "Somebody", isPlaying: true, duration: 200, elapsedAnchor: .now))!

    /// Looks a song up in a folder of its own, which is gone afterwards.
    private func withLibrary(_ answers: [String: (Int, String)], _ body: (LyricsLibrary, FakeServer) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-lyrics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeServer(answers)
        try await body(LyricsLibrary(server: URL(string: "http://localhost:9")!, folder: folder) { try await server.answer($0) }, server)
    }

    @Test func aSongIsAskedAboutOnceEvenAfterARestart() async throws {
        try await withLibrary(["get": (200, Self.synced)]) { library, server in
            let expected = LyricsResult.synced(SyncedLyrics(lrc: "[00:01.00]The kettle hums")!)
            #expect(await library.look(song) == expected)
            #expect(await library.look(song) == expected)
            #expect(await server.asked == ["get"])
        }
    }

    @Test func aSongTheServerDoesNotKnowByLengthIsSearched() async throws {
        try await withLibrary(["get": (404, "{}"), "search": (200, "[\(Self.plain),\(Self.synced)]")]) { library, server in
            guard case .synced = await library.look(song) else { Issue.record("no synced words"); return }
            #expect(await server.asked == ["get", "search"])
        }
    }

    @Test func wordsWithoutTimesAreBetterThanNone() async throws {
        try await withLibrary(["get": (200, Self.plain), "search": (200, "[\(Self.plain)]")]) { library, _ in
            #expect(await library.look(song) == .plain("The kettle hums"))
        }
    }

    /// The search came to nothing, but the words are there. Only an answer that found no better ones is kept.
    @Test(arguments: [(200, "[]", 2), (404, "{}", 2), (500, "oops", 4)])
    func theWordsOfTheRecordingItselfAreNotLost(status: Int, body: String, requests: Int) async throws {
        try await withLibrary(["get": (200, Self.plain), "search": (status, body)]) { library, server in
            #expect(await library.look(song) == .plain("The kettle hums"))
            #expect(await library.look(song) == .plain("The kettle hums"))
            #expect(await server.asked.count == requests)
        }
    }

    @Test func aSongWithoutARecordIsAskedAboutAgainAnotherDay() async throws {
        try await withLibrary(["get": (404, "{}"), "search": (200, "[]")]) { library, server in
            #expect(await library.look(song) == .unknown)
            await server.set("get", 200, Self.synced)
            guard case .synced = await library.look(song) else { Issue.record("still unknown"); return }
        }
    }

    @Test(arguments: [(429, "{}"), (500, "oops"), (200, "<html>"), (200, String(repeating: " ", count: 9 << 20))])
    func aServerInTroubleIsAFailure(status: Int, body: String) async throws {
        try await withLibrary(["get": (status, body), "search": (status, body)]) { library, _ in
            #expect(await library.look(song) == .failed)
        }
    }

    /// Every record comes with a second file that says the same again. Only one with word times is worth its room.
    @Test(arguments: [true, false]) func theFileWithWordTimesIsKept(hasWordSync: Bool) async throws {
        let file = #"version: '1.0'\nlines:\n- text: The kettle\n  start_ms: 1000\n  words:\n  - text: 'The '\n    start_ms: 1000\n  - text: kettle\n    start_ms: 1500\n    end_ms: 2000\n"#
        let record = Self.synced.dropLast() + #","hasWordSync":\#(hasWordSync),"lyricsfile":"\#(file)"}"#
        try await withLibrary(["get": (200, String(record))]) { library, server in
            let first = await library.look(song), kept = try #require(FileManager.default.contentsOfDirectory(at: library.folder, includingPropertiesForKeys: nil).first)
            #expect(await library.look(song) == first)
            #expect(await server.asked == ["get"])
            guard case .synced(let lyrics) = first else { Issue.record("no words"); return }
            #expect(lyrics.lines[0].cues.count == (hasWordSync ? 3 : 0))
            #expect(try String(contentsOf: kept, encoding: .utf8).contains("lyricsfile") == hasWordSync)
        }
    }

    /// Twenty records of a song with many words are more than a megabyte, since each has them three times over.
    @Test func aLongAnswerIsRead() async throws {
        let other = #"{"trackName":"Another","artistName":"Somebody","duration":200,"plainLyrics":"\#(String(repeating: "la ", count: 40_000))"}"#
        let answer = "[" + (Array(repeating: other, count: 19) + [Self.synced]).joined(separator: ",") + "]"
        #expect(answer.utf8.count > 2 << 20)
        try await withLibrary(["get": (404, "{}"), "search": (200, answer)]) { library, _ in
            guard case .synced = await library.look(song) else { Issue.record("no words"); return }
        }
    }

    /// Another server was chosen. Its words may be better, or the first one's are why it was changed.
    @Test func theFilesOfOneServerAreNotTheAnswersOfAnother() async throws {
        try await withLibrary(["get": (200, Self.synced)]) { library, server in
            _ = await library.look(song)
            let other = LyricsLibrary(server: URL(string: "http://localhost:10")!, folder: library.folder, load: library.load)
            _ = await other.look(song)
            #expect(await server.asked == ["get", "get"])
        }
    }

    /// Its documentation asks for an album and a length, which not every player names. The search needs neither.
    @Test func aServerThatWantsToKnowMoreIsSearched() async throws {
        try await withLibrary(["get": (400, "{}"), "search": (200, "[\(Self.synced)]")]) { library, server in
            guard case .synced = await library.look(song) else { Issue.record("no words"); return }
            #expect(await server.asked == ["get", "search"])
        }
    }

    /// A search it does not take says nothing about the song, so it can be tried again.
    @Test func aRefusedSearchIsNoAnswer() async throws {
        try await withLibrary(["get": (404, "{}"), "search": (400, "{}")]) { library, server in
            #expect(await library.look(song) == .failed)
            await server.set("search", 200, "[\(Self.synced)]")
            guard case .synced = await library.look(song) else { Issue.record("not asked again"); return }
        }
        try await withLibrary(["get": (200, Self.plain), "search": (400, "{}")]) { library, server in
            guard case .plain = await library.look(song) else { Issue.record("no words"); return }
            await server.set("search", 200, "[\(Self.synced)]")
            guard case .synced = await library.look(song) else { Issue.record("the words without times were kept"); return }
        }
    }

    @Test func withoutANetworkItFails() async throws {
        try await withLibrary([:]) { library, _ in #expect(await library.look(song) == .failed) }
    }

    @Test func aDamagedFileIsAskedForAgain() async throws {
        try await withLibrary(["get": (200, Self.synced)]) { library, server in
            _ = await library.look(song)
            for file in try FileManager.default.contentsOfDirectory(at: library.folder, includingPropertiesForKeys: nil) { try Data("{".utf8).write(to: file) }
            guard case .synced = await library.look(song) else { Issue.record("not asked again"); return }
            #expect(await server.asked == ["get", "get"])
        }
    }
}

@MainActor
@Suite("Lyrics on the island")
struct LyricsOnTheIslandTests {
    /// The island with a source whose lookups the test answers.
    @MainActor private final class Rig {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let source: NowPlayingSource
        let lyrics: LyricsSource
        private let host: ActivityHost

        init() {
            lyrics = LyricsSource { query in query.title == "Slow" ? await Self.never() : .plain("words of \(query.title)") }
            source = NowPlayingSource(artwork: ArtworkProvider(), lyrics: lyrics)
            host = ActivityHost(controller: controller)
            source.start(host)
        }

        nonisolated private static func never() async -> LyricsResult {
            try? await Task.sleep(for: .seconds(3600))
            return .unknown
        }

        var drawer: LyricsDrawer? {
            guard case .nowPlaying(let content)? = controller.model.activities[NowPlayingSource.activityID]?.content else { return nil }
            return content.lyrics
        }

        func play(_ title: String) {
            let line = #"{"type":"state","title":"\#(title)","artist":"Somebody","playing":true,"elapsed":1,"duration":200}"#
            source.receive(Data(line.utf8), at: Date())
        }
    }

    @Test func theDrawerFollowsTheSong() async {
        let rig = Rig()
        defer { rig.source.stop() }
        rig.play("One")
        #expect(rig.drawer == .closed)
        rig.lyrics.handle(.page(isSeen: true))
        rig.lyrics.handle(.toggled)
        #expect(rig.drawer == .asking)
        rig.lyrics.handle(.allowed(true))
        #expect(rig.drawer == .loading)
        await until { rig.drawer == .showing(.plain("words of One")) }
        #expect(rig.drawer == .showing(.plain("words of One")))
        rig.play("Two")
        #expect(rig.drawer == .loading)
        await until { rig.drawer == .showing(.plain("words of Two")) }
        #expect(rig.drawer == .showing(.plain("words of Two")))
        rig.lyrics.handle(.toggled)
        #expect(rig.drawer == .closed)
    }

    @Test func anotherSongDoesNotWaitForASlowAnswer() async {
        let rig = Rig()
        defer { rig.source.stop() }
        for input in [LyricsSession.Input.page(isSeen: true), .toggled, .allowed(true)] { rig.lyrics.handle(input) }
        rig.play("Slow")
        #expect(rig.drawer == .loading)
        rig.play("Next")
        await until { rig.drawer == .showing(.plain("words of Next")) }
        #expect(rig.drawer == .showing(.plain("words of Next")))
    }
}
