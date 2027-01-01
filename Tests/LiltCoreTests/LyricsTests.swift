import Foundation
import Testing
@testable import LiltCore

@Suite("Words with their moments")
struct SyncedLyricsTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func eachLineHasItsMoment() throws {
        let lyrics = try #require(SyncedLyrics(lrc: """
        [ti:A made-up song]
        [length: 03:20]
        [00:05.50] The kettle hums
        [00:09.250]the window glows
        [00:12]
        [01:02:34] and nobody goes
        """))
        #expect(lyrics.lines == [.init(time: 5.5, text: "The kettle hums"), .init(time: 9.25, text: "the window glows"),
                                 .init(time: 12, text: ""), .init(time: 62.34, text: "and nobody goes")])
    }

    @Test func aChorusIsWrittenOnce() throws {
        let lyrics = try #require(SyncedLyrics(lrc: "[00:30.00][00:10.00] La la\n[00:20.00] Verse"))
        #expect(lyrics.lines.map(\.time) == [10, 20, 30])
        #expect(lyrics.lines.map(\.text) == ["La la", "Verse", "La la"])
    }

    @Test func theFileCanShiftAllLines() throws {
        #expect(try #require(SyncedLyrics(lrc: "[offset:+500]\n[00:01.00]a\n[00:00.20]b")).lines.map(\.time) == [0, 0.5])
        #expect(try #require(SyncedLyrics(lrc: "[00:01.00]a\n[offset:-500]")).lines.map(\.time) == [1.5])
    }

    @Test func aFileCanTimeEachWord() throws {
        let line = try #require(SyncedLyrics(lrc: "[offset:+500]\n[00:01.50] <00:01.50> The <00:01.90> kettle <00:02.60>")).lines[0]
        #expect(line.text == "The kettle")
        #expect(line.cues.map(\.characters) == [0, 4, 10])
        #expect(zip(line.cues.map(\.time), [1, 1.4, 2.1]).allSatisfy { abs($0 - $1) < 1e-9 })
        // The line's own moment again, moments that go back, and a chorus that is timed once.
        for row in ["[00:01.00]<00:01.00>The kettle", "[00:01.00]<00:03.00>The <00:02.00>kettle", "[00:01.00][00:09.00]<00:01.00>The <00:01.40>kettle"] {
            let line = try #require(SyncedLyrics(lrc: row)).lines[0]
            #expect(line.text == "The kettle")
            #expect(line.cues.isEmpty)
        }
    }

    @Test(arguments: ["", "Just words\nwithout times", "[ar:Somebody]", "[00:10.00]\n[00:12.00]  ", "[00:99.00] no such second", "[a:b", "]["])
    func otherTextIsNoSyncedLyrics(_ text: String) {
        #expect(SyncedLyrics(lrc: text) == nil)
    }

    @Test func aHugeFileIsCut() throws {
        let lines = (0..<5000).map { "[\($0 / 60):\($0 % 60)] " + String(repeating: "x", count: 5000) }.joined(separator: "\n")
        let lyrics = try #require(SyncedLyrics(lrc: lines))
        #expect(lyrics.lines.count == SyncedLyrics.maximumLines)
        #expect(lyrics.lines[0].text.count == SyncedLyrics.maximumLineLength)
    }

    @Test func theLineAtAMoment() throws {
        let lyrics = try #require(SyncedLyrics(lrc: "[00:05.00]a\n[00:10.00]b\n[00:10.00]c"))
        #expect([0, 4.9, 5, 9.9, 10, 500].map { lyrics.index(at: $0) } == [nil, nil, 0, 0, 2, 2])
    }

    /// A line is lit while it is sung: from its time until the next line's, less a breath. Half of it has the light when
    /// half of that time is gone.
    @Test func theLightTakesAsLongAsTheLineIsSung() throws {
        let lyrics = try #require(SyncedLyrics(lrc: """
        [00:05.00]The kettle hums and hums
        [00:09.00]the window glows and glows
        [00:13.00]and nobody comes and goes
        [00:17.00]End
        """))
        let light = lyrics.light(of: 0)
        #expect(light.lowerBound == 5 - SyncedLyrics.lead)
        #expect(abs(light.upperBound - (5 - SyncedLyrics.lead + 4 * SyncedLyrics.sung)) < 1e-9)
        #expect(lyrics.lit(0, at: 4) == 0)
        #expect(abs(lyrics.lit(0, at: light.lowerBound + 2 * SyncedLyrics.sung) - 0.5) < 1e-9)
        // At 17 characters a second the light had gone through these 24 at 6.2 s, with the singer a third of the way in.
        #expect(lyrics.lit(0, at: 6.4) < 0.5)
        #expect(lyrics.lit(0, at: 8.5) == 1)
        // It has arrived before the next line begins, also where that one comes quickly.
        #expect(lyrics.light(of: 1).upperBound < 13 - SyncedLyrics.lead)
        let quick = try #require(SyncedLyrics(lrc: "[00:05.00]Seventeen letters\n[00:10.00]So quick\n[00:10.40]b"))
        #expect(quick.light(of: 1).upperBound < 10.4 - SyncedLyrics.lead)
        #expect(quick.lit(1, at: 10.4 - SyncedLyrics.lead) == 1)
    }

    /// An empty line says where the singer stops, and the light takes all the time until it, also for a word or two.
    @Test func anEmptyLineSaysWhereTheLineEnds() throws {
        for words in ["The kettle hums", "Hi"] {
            let lyrics = try #require(SyncedLyrics(lrc: "[00:05.00]\(words)\n[00:07.00]\n[00:20.00]Next"))
            #expect(abs(lyrics.light(of: 0).upperBound - (7 - SyncedLyrics.lead)) < 1e-9, "\(words)")
        }
    }

    /// Before a solo a line is not drawn out over all of it. It goes about as fast as the rest of the song.
    @Test func aLineLongBeforeTheNextGoesAtTheSongsPace() throws {
        let lyrics = try #require(SyncedLyrics(lrc: """
        [00:01.00]The kettle hums and hums
        [00:04.00]the window glows and glows
        [00:07.00]and nobody comes
        [00:37.00]Back again
        """))
        #expect(abs(lyrics.pace - 25.0 / 3) < 1e-9)
        let light = lyrics.light(of: 2)
        #expect(abs(light.upperBound - light.lowerBound - 16 / lyrics.pace * SyncedLyrics.slack) < 1e-9)
        #expect(light.upperBound < 10)
    }

    /// The characters of each line over the time until the next, for the middle one of the lines. A solo, or a line
    /// in a hurry, changes little.
    @Test func theSongSetsThePace() throws {
        func pace(_ lines: [(second: Int, characters: Int)]) throws -> Double {
            try #require(SyncedLyrics(lrc: lines.map { "[00:\(String(format: "%02d", $0.second))]" + String(repeating: "a", count: $0.characters) }.joined(separator: "\n"))).pace
        }
        #expect(try pace([(0, 10), (1, 12), (2, 30), (3, 4), (40, 1)]) == 12)
        #expect(try pace([(0, 10), (1, 12), (2, 4), (40, 1)]) == 11)
        // Within what people sing, and without any line close to the next one the usual pace.
        #expect(try pace([(0, 60), (2, 60), (4, 1)]) == SyncedLyrics.likelyPaces.upperBound)
        #expect(try pace([(0, 4), (5, 4), (10, 1)]) == SyncedLyrics.likelyPaces.lowerBound)
        #expect(try pace([(0, 30), (30, 1)]) == SyncedLyrics.usualPace)
    }

    @Test func theLightFollowsTheWordsThatHaveMoments() throws {
        let lyrics = try #require(SyncedLyrics(lrc: "[00:05.00]<00:05.00>One <00:06.00>two <00:09.00>six\n[00:20.00]<00:20.00>One <00:21.00>two<00:21.50>"))
        #expect([5, 5.5, 6, 7.5, 9].map { lyrics.lit(0, at: $0) * 11 } == [0, 2, 4, 6, 8])
        // The end of the last word is not told.
        #expect(lyrics.lit(0, at: 9.05) * 11 > 8 && lyrics.lit(0, at: 9.05) < 1)
        #expect(lyrics.lit(0, at: 9.5) == 1)
        #expect(lyrics.lit(1, at: 21.25) * 7 == 5.5)
        #expect(lyrics.lit(1, at: 21.5) == 1)
    }

    @Test func theDotsFillWhileNobodySingsAndAreGoneWhenTheSingerIsBack() {
        let rest = 10.0...20.0
        func dots(_ position: TimeInterval) -> RestDots { RestDots(at: position, in: rest) }
        #expect(dots(10).fills == [0, 0, 0] && dots(10).opacity == 0)
        #expect(dots(15).fills[0] == 1 && dots(15).fills[2] == 0 && dots(15).opacity == 1)
        #expect(dots(19.4).fills == [1, 1, 1])
        #expect(dots(20 - SyncedLyrics.lead).opacity < 0.01)
        // They fill in order and never empty, breathe a little, and never jump.
        let looks = stride(from: 10.0, through: 20, by: 1.0 / 30).map(dots)
        for (before, after) in zip(looks, looks.dropFirst()) {
            #expect(zip(before.fills, after.fills).allSatisfy { $0 <= $1 })
            #expect(after.fills[0] >= after.fills[1] && after.fills[1] >= after.fills[2])
            #expect(abs(after.scale - before.scale) < 0.1 && abs(after.opacity - before.opacity) < 0.2)
        }
    }

    @Test func aLongPauseIsARestAndAShortOneABreath() throws {
        let lyrics = try #require(SyncedLyrics(lrc: "[00:09.00]a\n[00:12.00]\n[00:13.00]b\n[00:20.00]\n[00:22.00]\n[00:31.00]c\n[00:40.00]"))
        #expect(lyrics.rest(at: nil) == 0...9)
        #expect(lyrics.rest(at: 0) == nil)
        #expect(lyrics.rest(at: 1) == nil, "a breath")
        #expect(lyrics.rest(at: 3) == 20...31)
        #expect(lyrics.rest(at: 6) == nil, "nothing comes any more")
        #expect(try #require(SyncedLyrics(lrc: "[00:02.00]a")).rest(at: nil) == nil)
    }

    private func song(at elapsed: TimeInterval, rate: Double = 1, playing: Bool = true) -> NowPlayingContent {
        NowPlayingContent(title: "A", artist: "B", isPlaying: playing, duration: 200, elapsed: elapsed, elapsedAnchor: Self.start, rate: rate)
    }

    /// The view wakes up at the turns alone, so at each of them the next line must be the one that shows.
    @Test(arguments: [0.0, 7.3, 61.77], [1.0, 1.25, 0.5])
    func atEachTurnTheNextLineLightsUp(elapsed: TimeInterval, rate: Double) throws {
        let lyrics = try #require(SyncedLyrics(lrc: (1...20).map { "[\($0 * 5 / 60):\($0 * 5 % 60).\($0)] line" }.joined(separator: "\n")))
        let song = song(at: elapsed, rate: rate)
        for (index, turn) in lyrics.turns(of: song).enumerated() where turn > Self.start {
            #expect(lyrics.index(of: song, at: turn) == index)
            #expect(lyrics.index(of: song, at: turn - 0.05) == (index == 0 ? nil : index - 1))
        }
    }

    @Test func aPausedSongHasNoTurns() throws {
        let lyrics = try #require(SyncedLyrics(lrc: "[00:05.00]a\n[00:10.00]b"))
        #expect(lyrics.turns(of: song(at: 7, playing: false)).isEmpty)
        #expect(lyrics.turns(of: song(at: 7, rate: 0)).isEmpty)
        #expect(lyrics.index(of: song(at: 7, playing: false), at: Self.start + 100) == 0)
    }
}

@Suite("What to look up")
struct LyricsQueryTests {
    private func query(_ title: String, artist: String = "Somebody", album: String = "", duration: TimeInterval? = nil) -> LyricsQuery? {
        LyricsQuery(NowPlayingContent(title: title, artist: artist, album: album, isPlaying: true, duration: duration, elapsedAnchor: .now))
    }

    @Test(arguments: [
        ("Kettle (Official Video)", "Kettle"), ("Kettle [Remastered 2011]", "Kettle"), ("Kettle - 2009 Remaster", "Kettle"),
        ("Kettle - Remastered 2011", "Kettle"), ("Kettle (feat. A Friend) [Official Audio]", "Kettle"), ("Kettle feat. A Friend", "Kettle"), ("A Feat of Strength", "A Feat of Strength"),
        ("Kettle (Part Two)", "Kettle (Part Two)"), ("Kettle - Live", "Kettle - Live"), ("(Official Video)", "(Official Video)"),
        ("Videotape", "Videotape"), ("  Kettle ", "Kettle"),
    ])
    func whatPlayersAddToATitleIsLeftOut(title: String, plain: String) {
        #expect(query(title)?.title == plain)
    }

    @Test func withoutATitleOrAnArtistThereIsNothingToAsk() {
        #expect(query("") == nil)
        #expect(query("Kettle", artist: "  ") == nil)
    }

    @Test func theServerGetsNoMoreThanItNeeds() throws {
        let server = try #require(URL(string: "http://localhost:9/base"))
        let song = try #require(query("Salt & Pepper + 1", artist: "Émile", album: "Kitchen", duration: 201.4))
        #expect(song.recordURL(on: server)?.absoluteString
            == "http://localhost:9/base/api/get?track_name=Salt%20%26%20Pepper%20%2B%201&artist_name=%C3%89mile&album_name=Kitchen&duration=201")
        #expect(song.searchURL(on: server)?.absoluteString
            == "http://localhost:9/base/api/search?track_name=Salt%20%26%20Pepper%20%2B%201&artist_name=%C3%89mile")
        #expect(try #require(query("Mix", duration: 5000)?.recordURL(on: server)).query()?.contains("duration") == false)
    }

    @Test func aRecordSaysWhatItHas() {
        #expect(LyricsRecord(instrumental: true, plainLyrics: "x").result == .instrumental)
        #expect(LyricsRecord(plainLyrics: "x", syncedLyrics: "nonsense").result == .plain("x"))
        #expect(LyricsRecord(plainLyrics: " \n").result == .unknown)
        guard case .synced = LyricsRecord(plainLyrics: "x", syncedLyrics: "[00:01.00]x").result else { Issue.record("not synced"); return }
    }

    private func record(_ words: String, _ duration: Double?, synced: Bool = true, title: String? = "Kettle", artist: String? = "Émile") -> LyricsRecord {
        LyricsRecord(trackName: title, artistName: artist, duration: duration, plainLyrics: words, syncedLyrics: synced ? "[00:01.00]\(words)" : nil)
    }

    @Test func aSearchFindsTheSongOfTheSameLength() throws {
        let song = try #require(query("Kettle", artist: "Émile", duration: 201)), unmeasured = try #require(query("Kettle", artist: "Émile"))
        let cover = record("cover", 260), words = record("words", 200, synced: false), near = record("near", 202)
        #expect(LyricsRecord.best(of: [cover, words, near], for: song) == near)
        #expect(LyricsRecord.best(of: [cover, words], for: song) == words)
        #expect(LyricsRecord.best(of: [cover], for: song) == nil)
        #expect(LyricsRecord.best(of: [words, cover], for: unmeasured) == cover)
        // The times of a cut that is two seconds longer drift.
        let exact = record("exact", 201)
        #expect(LyricsRecord.best(of: [near, exact], for: song) == exact)
        #expect(LyricsRecord.best(of: [record("unsaid", nil)], for: song) == nil)
    }

    /// The server finds records by some of the words, so another song of the same length can be among them.
    @Test(arguments: [
        ("Kettle", "Emile", true), ("KETTLE!", "émile", true), ("Kettle (Remastered 2011)", "Émile", true), ("Kettle feat. Ada", "Émile", true), ("Kettle", "Émile & Ada", true),
        ("Kettle Drum", "Émile", false), ("The Kettle", "Émile", false), ("Kettle (Live)", "Émile", false),
        ("Kettle", "The Tribute Band", false), ("Kettle", nil, false), (nil, "Émile", false),
    ] as [(String?, String?, Bool)])
    func aSearchLeavesOutOtherSongs(title: String?, artist: String?, isIt: Bool) throws {
        for duration in [201.0, nil] {
            let song = try #require(query("Kettle", artist: "Émile", duration: duration))
            #expect((LyricsRecord.best(of: [record("words", 201, title: title, artist: artist)], for: song) != nil) == isIt)
        }
    }

    @Test(arguments: [
        ("The Beatles", "Beatles", true), ("AC/DC", "ACDC", true), ("Simon & Garfunkel", "Simon and Garfunkel", true),
        ("Ada feat. Bo", "Ada ft. Bo", true), ("Ada, Bo & Cy", "Bo", true), ("Ada x Bo", "Ada / Bo", true),
        ("Earth, Wind & Fire", "Earth Wind and Fire", true), ("The The", "The The", true),
        ("Pink", "Pink Floyd", false), ("The Beatles", "The Beatles Tribute Band", false), ("The Band", "The Steve Miller Band", false),
        ("The The", "The Band", false), ("Ada & Bo", "Ada & Cy", false), ("+", "Ada", false), ("+", "+", true),
    ] as [(String, String, Bool)])
    func artistsAreComparedByName(asked: String, named: String, isIt: Bool) throws {
        let song = try #require(query("Kettle", artist: asked, duration: 201))
        #expect((LyricsRecord.best(of: [record("words", 201, artist: named)], for: song) != nil) == isIt)
    }

    @Test func aNameThatIsAllSignsIsCompared() throws {
        let song = try #require(query("★", artist: "!!!", duration: 201))
        #expect(LyricsRecord.best(of: [record("words", 201, title: "★", artist: "!!!")], for: song) != nil)
        #expect(LyricsRecord.best(of: [record("words", 201, title: "?", artist: "!!!")], for: song) == nil)
        #expect(LyricsRecord.best(of: [record("words", 201, title: "★", artist: "???")], for: song) == nil)
    }
}

@Suite("The lyrics drawer")
struct LyricsSessionTests {
    private static func song(_ title: String) -> LyricsQuery {
        LyricsQuery(NowPlayingContent(title: title, artist: "Somebody", isPlaying: true, elapsedAnchor: .now))!
    }
    private let a = song("A"), b = song("B")

    private func opened(allowed: Bool = true) -> LyricsSession {
        var session = LyricsSession()
        for input in [LyricsSession.Input.allowed(allowed), .track(a), .page(isSeen: true), .toggled] { _ = session.handle(input) }
        return session
    }

    @Test func nothingIsAskedBeforeTheUserWantsIt() {
        var session = LyricsSession()
        #expect(session.handle(.allowed(true)) == [])
        #expect(session.handle(.track(a)) == [])
        #expect(session.handle(.page(isSeen: true)) == [])
        #expect(session.drawer == .closed)
        #expect(session.handle(.toggled) == [.look(a)])
        #expect(session.drawer == .loading)
    }

    @Test func theUserIsAskedFirst() {
        var session = opened(allowed: false)
        #expect(session.drawer == .asking)
        #expect(session.handle(.track(b)) == [])
        #expect(session.handle(.allowed(true)) == [.look(b)])
    }

    @Test func aSongIsAskedAboutOnce() {
        var session = opened()
        #expect(session.handle(.track(a)) == [])
        #expect(session.handle(.found(.instrumental, for: a)) == [])
        #expect(session.drawer == .showing(.instrumental))
        #expect(session.handle(.track(b)) == [.look(b)])
        #expect(session.handle(.track(a)) == [.cancel])
        #expect(session.drawer == .showing(.instrumental))
    }

    @Test func closingTheIslandOrTheDrawerStopsTheRequest() {
        for input in [LyricsSession.Input.page(isSeen: false), .toggled, .allowed(false)] {
            var session = opened()
            #expect(session.handle(input) == [.cancel])
        }
    }

    @Test func songsThatPlayWhileTheIslandIsClosedAreNotAskedAbout() {
        var session = opened()
        _ = session.handle(.found(.instrumental, for: a))
        #expect(session.handle(.page(isSeen: false)) == [])
        #expect(session.handle(.track(b)) == [])
        #expect(session.handle(.page(isSeen: true)) == [.look(b)], "the drawer is still open")
    }

    @Test func aLateAnswerIsForItsOwnSong() {
        var session = opened()
        _ = session.handle(.track(b))
        #expect(session.handle(.found(.instrumental, for: a)) == [])
        #expect(session.drawer == .loading)
    }

    @Test func aFailureIsTriedAgain() {
        var session = opened()
        #expect(session.handle(.found(.failed, for: a)) == [])
        #expect(session.drawer == .showing(.failed))
        #expect(session.handle(.retry) == [.look(a)])
        _ = session.handle(.found(.failed, for: a))
        _ = session.handle(.page(isSeen: false))
        #expect(session.handle(.page(isSeen: true)) == [.look(a)])
    }

    /// The server may know the times as well and not have said so in time. Final words come from a file at once.
    @Test func wordsWithoutTimesAreLookedUpAgainTheNextTimeSomebodyLooks() {
        var session = opened()
        #expect(session.handle(.found(.plain("la"), for: a)) == [])
        #expect(session.handle(.page(isSeen: false)) == [])
        #expect(session.handle(.page(isSeen: true)) == [.look(a)])
        #expect(session.drawer == .showing(.plain("la")))
        // No answer at all is no reason to take the words away.
        #expect(session.handle(.found(.failed, for: a)) == [])
        #expect(session.drawer == .showing(.plain("la")))
        _ = session.handle(.page(isSeen: false))
        #expect(session.handle(.page(isSeen: true)) == [.look(a)])
        #expect(session.handle(.found(.instrumental, for: a)) == [])
        #expect(session.drawer == .showing(.instrumental))
        _ = session.handle(.page(isSeen: false))
        #expect(session.handle(.page(isSeen: true)) == [])
    }

    /// The words were let go in the meantime, so there is nothing to improve, and a failure is one.
    @Test func aFailureIsNotAskedAboutInALoop() {
        var session = opened()
        _ = session.handle(.found(.plain("la"), for: a))
        _ = session.handle(.page(isSeen: false))
        _ = session.handle(.page(isSeen: true))
        for number in 1...20 {
            let other = LyricsQuery(NowPlayingContent(title: "Song \(number)", artist: "Somebody", isPlaying: true, elapsedAnchor: .now))!
            _ = session.handle(.track(other))
            _ = session.handle(.found(.instrumental, for: other))
        }
        #expect(session.handle(.track(a)) == [.look(a)])
        #expect(session.handle(.found(.failed, for: a)) == [])
        #expect(session.drawer == .showing(.failed))
    }

    @Test func aTrackWithoutAnArtistHasNoWords() {
        var session = opened()
        #expect(session.handle(.track(nil)) == [.cancel])
        #expect(session.drawer == .showing(.unknown))
    }

    @Test func thePageGrowsByTheDrawer() {
        func height(_ drawer: LyricsDrawer) -> Double {
            var content = NowPlayingContent(title: "A", artist: "B", isPlaying: true, elapsedAnchor: .now)
            content.lyrics = drawer
            let activity = Activity(id: "nowplaying", source: "nowplaying", priority: .active, content: .nowPlaying(content), startedAt: .now)
            return IslandLayout.expandedSize(for: .activity("nowplaying"), activity: activity, notch: .simulated(menuBarHeight: 32)).height
        }
        #expect(height(.loading) == height(.closed) + IslandLayout.lyricsRowHeight)
        #expect(height(.showing(.unknown)) == height(.loading), "the page does not jump when the words arrive")
    }
}

@Suite("Which page is on screen")
struct ShownPageTests {
    /// Words are looked up only for the page that shows them. The island stays open on another page for as long
    /// as the user likes, and pinned also while the Mac sleeps.
    @Test func anOpenIslandShowsOnePage() {
        let now = Date(timeIntervalSinceReferenceDate: 0), song: ActivityID = "song", timer: ActivityID = "timer"
        var model = IslandModel()
        for (id, content) in [(song, ActivityContent.nowPlaying(NowPlayingContent(title: "A", artist: "B", isPlaying: true, elapsedAnchor: now))),
                              (timer, .timer(TimerContent(label: "Tea", duration: 60, phase: .paused(remaining: 30))))] {
            _ = model.reduce(.upsert(Activity(id: id, source: "test", priority: .active, content: content, startedAt: now), alert: false), now: now)
        }
        #expect(!model.showsPage(of: song))
        _ = model.reduce(.command(.expand), now: now)
        _ = model.reduce(.selectPage(.activity(song)), now: now)
        #expect(model.showsPage(of: song) && !model.showsPage(of: timer))
        _ = model.reduce(.selectPage(.activity(timer)), now: now)
        #expect(!model.showsPage(of: song) && model.showsPage(of: timer))
        _ = model.reduce(.togglePin, now: now)
        _ = model.reduce(.suppress(.asleep, true), now: now)
        #expect(!model.showsPage(of: timer))
    }
}

@Suite("Where the lines stand")
struct LyricsStageTests {
    /// Two lines, a rest, a line of two rows, and an empty line at the end.
    private let stage = LyricsStage(heights: [20, 20, 0, 40, 0], gap: 10, dots: 16)

    @Test func theDotsHaveRoomOnlyWhileTheRestLasts() {
        let singing = LyricsStage.Moment(line: 1, isResting: false), resting = LyricsStage.Moment(line: 2, isResting: true)
        #expect([0, 1, 3].map { stage.top(of: $0, at: singing) } == [0, 30, 60])
        #expect([0, 1, 3].map { stage.top(of: $0, at: resting) } == [0, 30, 86])
        #expect(stage.dotsTop(at: resting) == 60)
        #expect(stage.top(of: 0, at: .init(line: nil, isResting: true)) == 26, "the song begins without words")
    }

    @Test func whatIsSungStandsWhereOneReads() {
        #expect(stage.focus(at: .init(line: nil, isResting: true)) == 0)
        #expect(stage.focus(at: .init(line: 1, isResting: false)) == 30)
        #expect(stage.focus(at: .init(line: 2, isResting: true)) == 60)
        #expect(stage.focus(at: .init(line: 2, isResting: false)) == stage.top(of: 3, at: .init(line: 2, isResting: false)), "a breath: the next line")
        #expect(stage.focus(at: .init(line: 4, isResting: false)) == 60, "the last words stay")
        #expect(stage.end == 60)
    }

    @Test func onlyLinesThatCanBeSeenAreDrawn() {
        let moment = LyricsStage.Moment(line: 0, isResting: false)
        #expect(stage.lines(from: 0, to: 60, at: moment) == [0, 1])
        #expect(stage.lines(from: 25, to: 61, at: moment) == [1, 3])
        #expect(stage.lines(from: -500, to: 500, at: moment) == [0, 1, 3])
    }
}
