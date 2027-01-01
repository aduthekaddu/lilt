import Foundation
import Testing
@testable import Lilt
import LiltCore

/// The Now Playing page against the track the player reports, through the real source, controller
/// and artwork. The views are `EagerRenderer`s: they re-read inside every notification, which
/// SwiftUI does only sometimes (see `StoreThenNotifyRegistrar`), so a page that could be left on
/// an old track here always is. They prove that contract. They are not SwiftUI.
/// `NowPlayingRenderedPageTests` hosts the real views.
///
/// `Island.wait` moves the source's presence deadline only. The controller reduces events at
/// `Date()` and its peek, settle and click timers are real dispatch timers. Artwork hold expiry
/// uses wall time. These tests do not advance those clocks. A delay below is a gap on the
/// source's clock, in the order the lifecycle driver uses.
@MainActor
@Suite("Now Playing page follows the track")
struct NowPlayingPageTests {
    /// The run that failed on screen: the player starts and the first track peeks; the island opens
    /// on the Now Playing page; Forward reports nothing for 0.5 s on the source clock, then the
    /// next track. `openDuringThePeek` false swipes the peek away in the model first. `wait` does
    /// not run the controller's peek timer.
    @Test(arguments: everyMotion, [true, false])
    func nextThroughTheMetadataGap(motion: MotionSystem, openDuringThePeek: Bool) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.expectShowsLastReport(in: .peek)
        if !openDuringThePeek {
            // The peek ends; the wings stay.
            island.send(.swipe(.up))
            island.expectShowsLastReport(in: .compact)
        }
        island.wait(openDuringThePeek ? 3 : 6)
        island.openNowPlaying()
        island.expectShowsLastReport(in: .expanded)

        island.nothing(after: 1.6)
        // Through the gap the page holds the track it had.
        island.expectShowsLastReport(in: .expanded)
        island.play(.interruptible, after: 0.5)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.duration == 187)

        island.skip(to: .notch, after: 3.6)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.title == "Notch")
    }

    /// A live stream reports an endless duration. It shows like any other track, with nothing to seek within.
    @Test func aLiveStreamShowsWithoutADuration() {
        let island = Island()
        var stream = Track.springConstant
        stream.duration = .infinity
        island.play(stream, elapsed: 40)
        island.openNowPlaying()
        island.expectUpToDate()
        #expect(island.page.shown.kind == .expanded)
        #expect(island.page.shown.track?.title == "Spring Constant")
        #expect(island.page.shown.track?.elapsed == 40)
        #expect(island.page.shown.track?.duration == nil)
    }

    /// A radio may name only the station, and some players name nothing. The title line takes the
    /// first there is of the title, the artist, the album and the app, and the byline what is left.
    @Test(arguments: [
        ("", "The Dampers", "Critically Damped", ["The Dampers", "", "Critically Damped"]),
        ("  ", "", "Critically Damped", ["Critically Damped", "", ""]),
        ("", "", "", ["Test Player", "", ""]),
    ])
    func aTrackWithoutATitleIsShown(title: String, artist: String, album: String, shown: [String]) {
        let island = Island()
        island.source.appName = { $0 == "dev.lilt.testplayer" ? "Test Player" : nil }
        var track = Track.springConstant
        (track.title, track.artist, track.album) = (title, artist, album)
        island.play(track)
        #expect(island.page.shown.kind == .peek)
        island.openNowPlaying()
        #expect(island.page.shown.kind == .expanded)
        #expect(island.page.shown.track.map { [$0.title, $0.artist, $0.album] } == shown)
    }

    /// Chrome Beta is an app of its own, although its name starts with Chrome's.
    @Test(arguments: [("com.google.Chrome.helper", true), ("com.google.Chrome.helper.plugin", true), ("com.google.Chrome.beta.helper", false),
                      ("com.google.Chrome.beta", false), ("com.google.Chrome", false)])
    func onlyAnAppsOwnHelperSpeaksForIt(process: String, isItsHelper: Bool) {
        #expect(AudioDevices.isHelper(process, of: "com.google.Chrome") == isItsHelper)
    }

    /// A song goes on in one tab of a browser, and a video in another is paused.
    @Test func aPausedTrackStaysOnTheIslandWhileItsAppIsHeard() {
        let island = Island()
        var heard = true, asked: [String] = []
        island.source.playsSound = { asked.append($0); return heard }
        island.play(.springConstant)
        island.play(.springConstant, playing: false, after: 5)
        island.wait(25)
        #expect(island.model.activities[NowPlayingSource.activityID] != nil)
        #expect(asked == ["dev.lilt.testplayer"])
        heard = false
        island.wait(25)
        #expect(island.model.activities[NowPlayingSource.activityID] == nil)
    }

    /// Nothing names it: an app that is not running, or none at all. The track before it goes, as
    /// when the player reports nothing.
    @Test(arguments: ["com.example.gone", nil] as [String?])
    func aTrackNothingNamesIsNoTrack(bundle: String?) {
        let island = Island()
        island.source.appName = { _ in nil }
        island.play(.springConstant)
        var nameless = Track.springConstant.from(bundle)
        (nameless.title, nameless.artist, nameless.album) = ("", "", "")
        island.play(nameless, after: 5)
        island.wait(2)
        #expect(island.modelShows.track == nil)
        #expect(island.model.activities[NowPlayingSource.activityID] == nil)
    }

    /// The bridge sends a cover once. One that came before anything named the track is there when a title comes.
    @Test func theCoverOfATrackThatIsNamedLaterIsKept() {
        let island = Island()
        island.source.appName = { _ in nil }
        var nameless = Track.springConstant
        (nameless.title, nameless.artist, nameless.album) = ("", "", "")
        island.play(nameless)
        island.play(.springConstant, after: 1)
        island.openNowPlaying()
        #expect(island.artwork.image(Track.springConstant.artworkID) != nil)
        island.expectShowsLastReport(in: .expanded)
    }

    /// A player that changes tracks without reporting nothing in between.
    @Test(arguments: everyMotion)
    func nextWithoutAGap(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        for track in [Track.interruptible, .notch, .springConstant] {
            island.skip(to: track, gap: 0, after: 2)
            island.expectShowsLastReport(in: .expanded)
        }
    }

    /// Back to the track before, whose cover the island still has.
    @Test(arguments: everyMotion)
    func previousThroughTheMetadataGap(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        island.skip(to: .interruptible, after: 2)
        island.expectShowsLastReport(in: .expanded)
        island.skip(to: .springConstant, after: 2)
        island.expectShowsLastReport(in: .expanded)
        island.skip(to: .notch, after: 0.2)
        island.skip(to: .interruptible, after: 0.2)
        island.expectShowsLastReport(in: .expanded)
    }

    /// Skips in quick succession: during a gap (the test player publishes only the latest skip, after
    /// its own gap), just after a new track arrived, and tracks that follow each other within 0.1 s.
    @Test(arguments: everyMotion)
    func quickSuccessiveSkips(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        // Forward twice within the gap: nothing, then the second track's report.
        island.nothing(after: 1)
        island.play(.notch, after: 0.5 + 0.3)
        island.expectShowsLastReport(in: .expanded)
        // Forward again 0.2 s after it arrived.
        island.skip(to: .springConstant, after: 0.2)
        island.expectShowsLastReport(in: .expanded)
        // Three tracks 0.1 s apart, then one 0.05 s later.
        island.play(.interruptible, after: 0.1)
        island.play(.notch, after: 0.1)
        island.play(.springConstant, after: 0.1)
        island.play(.interruptible, after: 0.05)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.title == Track.interruptible.title)
    }

    /// The player quits: after the gap's grace the activity ends and the open island goes Home. A
    /// new player starts; its track is not shown with the old player's cover, and its page, once
    /// chosen, follows its skips.
    @Test(arguments: everyMotion)
    func aPlayerThatQuitsAndAnotherThatStarts(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        island.skip(to: .interruptible, after: 2)
        island.expectShowsLastReport(in: .expanded)

        island.nothing(after: 1)
        island.wait(1.5)
        island.expectUpToDate()
        #expect(island.model.activities[NowPlayingSource.activityID] == nil)
        #expect(island.page.shown == PageShown(.expanded(page: .home, activity: nil)))

        let other = Track.notch.from("com.apple.Music")
        island.play(other, after: 1)
        island.expectUpToDate()
        #expect(island.page.shown.kind == .expanded)
        island.send(.selectPage(.activity(NowPlayingSource.activityID)))
        island.expectShowsLastReport(in: .expanded)
        island.skip(to: Track.springConstant.from("com.apple.Music"), after: 2)
        island.expectShowsLastReport(in: .expanded)
    }

    /// A different artist with the same title is a new track: the byline changes, the title stays.
    @Test(arguments: everyMotion)
    func theSameTitleByAnotherArtist(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        island.skip(to: Track.springConstant.by("The Overshoots"), after: 2)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.artist == "The Overshoots")
        island.skip(to: Track.springConstant.by("The Overshoots"), gap: 0, after: 2)
        island.skip(to: .springConstant, gap: 0, after: 0.1)
        island.expectShowsLastReport(in: .expanded)
    }

    /// Closed, a track change updates the wings (without peeks) or peeks; the island opened from either
    /// shows the latest track.
    @Test(arguments: everyMotion, [true, false])
    func closedIslandsShowTheLatestTrack(motion: MotionSystem, peeks: Bool) {
        let island = Island(motion: motion, peeks: peeks)
        island.play(.springConstant)
        island.expectShowsLastReport(in: peeks ? .peek : .compact)
        island.skip(to: .interruptible, after: 1)
        island.expectShowsLastReport(in: peeks ? .peek : .compact)
        island.skip(to: .notch, gap: 0, after: 0.2)
        island.expectShowsLastReport(in: peeks ? .peek : .compact)
        island.send(.command(.expand))
        island.expectShowsLastReport(in: .expanded)
        island.skip(to: .springConstant, after: 2)
        island.expectShowsLastReport(in: .expanded)
        island.send(.command(.collapse))
        island.skip(to: .interruptible, after: 2)
        island.expectShowsLastReport(in: peeks ? .peek : .compact)
    }

    /// The island was left on Home. A player that starts, or changes track, while it is closed is
    /// what the next open shows, long after its peek has gone.
    @Test func aTrackThatStartedSinceTheIslandClosedIsWhatOpens() {
        let island = Island()
        func openAndClose(on page: ExpandedPage) {
            island.send(.command(.expand))
            #expect(island.model.expansion.page == page)
            island.send(.selectPage(.home))
            island.send(.command(.collapse))
        }
        openAndClose(on: .home)
        island.play(.springConstant, after: 1)
        island.send(.swipe(.up))
        openAndClose(on: .activity(NowPlayingSource.activityID))
        island.play(.springConstant, playing: false, elapsed: 8, after: 8)
        openAndClose(on: .home)
        island.skip(to: .interruptible, after: 2)
        island.send(.swipe(.up))
        island.send(.command(.expand))
        island.expectShowsLastReport(in: .expanded)
    }

    /// Pausing, playing and seeking change the controls and the clock, not the track.
    @Test(arguments: everyMotion)
    func pausePlayAndSeek(motion: MotionSystem) {
        let island = Island(motion: motion)
        island.play(.springConstant)
        island.openNowPlaying()
        island.play(.springConstant, playing: false, elapsed: 8, after: 8)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.isPlaying == false)
        island.play(.springConstant, playing: true, elapsed: 8, after: 2)
        island.play(.springConstant, playing: true, elapsed: 120, after: 1)
        island.expectShowsLastReport(in: .expanded)
        #expect(island.page.shown.track?.position(at: island.now) == 120)
    }

    /// The lifecycle driver's steps, twice: a track, the Now Playing page, two Nexts, a script
    /// activity, Home, close, the player quits. `openAfter` is how far `Island.wait` moves the
    /// source clock. It does not run the controller's peek timer. The swipe, when `openAfter`
    /// is past the peek duration, dismisses the peek in the model directly. On screen the first
    /// Next of the second lifecycle was one of the skips that stayed on the old track.
    @Test(arguments: everyMotion, [3.0, 6.0])
    func theLifecycleDriversSteps(motion: MotionSystem, openAfter: TimeInterval) {
        let island = Island(motion: motion)
        let audit = Activity(id: "ext:cli/audit-lifecycle", source: "external", priority: .active,
                             content: .generic(GenericContent(title: "Audit lifecycle", symbol: "sparkles")), startedAt: island.now)
        for lifecycle in 1...2 {
            island.play(.springConstant, after: 1)
            if openAfter > 2.8 { island.send(.swipe(.up)) }
            island.wait(openAfter)
            island.send(.command(.expand))
            island.wait(0.6)
            island.send(.pointerEntered)
            island.send(.selectPage(.activity(NowPlayingSource.activityID)))
            island.expectShowsLastReport(in: .expanded, "lifecycle \(lifecycle), opened")
            island.skip(to: .interruptible, after: 0.4)
            island.expectShowsLastReport(in: .expanded, "lifecycle \(lifecycle), first Next")
            island.skip(to: .notch, after: 3)
            island.expectShowsLastReport(in: .expanded, "lifecycle \(lifecycle), second Next")

            island.send(.upsert(audit, alert: false))
            island.send(.selectPage(.activity(audit.id)))
            island.send(.selectPage(.home))
            island.send(.end(audit.id))
            island.send(.command(.collapse))
            island.send(.pointerExited)
            // The player quits.
            island.nothing(after: 0.2)
            island.wait(1.5)
            island.expectUpToDate("lifecycle \(lifecycle), player quit")
            #expect(island.model.activities[NowPlayingSource.activityID] == nil)
        }
    }

    // MARK: - The general rule

    /// After any sequence of reports, island events and pauses, what the page is given is what the
    /// model presents, its track is the one last reported, and its cover is that track's. Reports
    /// mix tracks, the same title by another artist, a track without artwork or duration, pauses,
    /// seeks, gaps that end or outlast their grace, and players that change; events open, close,
    /// change pages, dismiss peeks and add and end another activity. A pause moves the source's
    /// presence clock only. It does not fire the controller's timers or expire artwork.
    @Test(arguments: [1, 7, 42, 1234, 99_991, 271_828] as [UInt64])
    func afterAnySequenceThePageShowsTheLastReport(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        func pick<T>(_ items: [T]) -> T { items[Int(random.next() % UInt64(items.count))] }
        let island = Island(motion: pick(everyMotion), peeks: random.next() % 4 != 0)
        let tracks = Track.player + [Track.springConstant.by("The Overshoots"),
                                     Track(title: "Untitled", artist: "", album: "Demos", duration: nil, artworkID: nil)]
        let players: [String?] = ["dev.lilt.testplayer", "com.apple.Music", nil]
        var player = players[0]
        let other = Activity(id: "ext:cli/build", source: "external", priority: .active,
                             content: .generic(GenericContent(title: "Building", symbol: "hammer")), startedAt: island.now)
        var reports = 0
        for step in 0..<400 {
            let delay = Double(random.next() % 9) / 8
            switch random.next() % 20 {
            case 0...5:
                var track = pick(tracks)
                track.bundle = player
                island.play(track, playing: random.next() % 5 != 0, elapsed: Double(random.next() % 64) * 4, after: delay)
                reports += 1
            case 6, 7: island.nothing(after: delay)
            case 8: island.wait(delay + Double(random.next() % 6) / 2)
            case 9: player = pick(players)
            case 10: island.send(.command(.expand))
            case 11: island.send(.command(.collapse))
            case 12: island.send(.selectPage(.activity(NowPlayingSource.activityID)))
            case 13: island.send(.selectPage(pick([.home, .activity(other.id)])))
            case 14: island.send(.swipe(.up))
            case 15: island.send(.upsert(other, alert: random.next() % 2 == 0))
            case 16: island.send(.end(other.id))
            default: island.send(pick([.pointerEntered, .pointerExited, .clicked, .clickedOutside]))
            }

            let context = Comment(rawValue: "seed \(seed), step \(step): \(island.page.shown)")
            island.expectUpToDate(context)
            if case .nowPlaying(let content)? = island.model.activities[NowPlayingSource.activityID]?.content {
                #expect(content == island.reported, context)
            }
            if let shown = island.page.shown.track {
                #expect(shown == island.reported, context)
                if let id = shown.artworkID {
                    #expect(island.cover.shown == CoverShown(face: .artwork(id), hasImage: true, hasTint: true), context)
                }
            }
        }
        #expect(reports > 60)
    }
}

/// SplitMix64: small, fast and the same on every machine.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
