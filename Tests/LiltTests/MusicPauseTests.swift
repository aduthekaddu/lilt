import Foundation
import LiltCore
import Testing
@testable import Lilt

/// The user's music around a tune.
@MainActor
@Suite("Music waits for a tune")
struct MusicPauseTests {
    @MainActor
    private final class Player {
        let pause = MusicPause(breath: 0.02)
        /// What it says. Its word that it paused can come late.
        var said: NowPlayingContent? {
            didSet { pause.report = said.map(NowPlayingSession.Report.track) ?? .empty }
        }
        var told: [MediaCommand] = []

        init(_ first: NowPlayingContent?) {
            said = first
            pause.report = first.map(NowPlayingSession.Report.track) ?? .unknown
            pause.send = { [unowned self] in told.append($0) }
        }
    }

    private nonisolated static func track(playing: Bool, app: String = "com.example.player") -> NowPlayingContent {
        NowPlayingContent(title: "Spring", artist: "A", sourceBundleID: app, isPlaying: playing, elapsedAnchor: .distantPast)
    }

    private func settle() async { try? await Task.sleep(for: .seconds(0.2)) }

    /// Also when the tune is stopped before the player has said that it paused.
    @Test(arguments: [false, true])
    func itPausesAndGoesOn(isStillSaidToPlay: Bool) async {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        #expect(player.told == [.pause])
        player.said = Self.track(playing: isStillSaidToPlay)
        player.pause.listen(false)
        #expect(player.told == [.pause])
        await until { player.told.count > 1 }
        #expect(player.told == [.pause, .play])
    }

    @Test func aSecondTuneRightAfterTheFirstKeepsItWaiting() async {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        player.said = Self.track(playing: false)
        player.pause.listen(false)
        player.pause.listen(true)
        await settle()
        #expect(player.told == [.pause])
        player.pause.listen(false)
        await until { player.told.count > 1 }
        #expect(player.told == [.pause, .play])
    }

    @Test func musicThatDidNotPlayStaysAsItIs() async {
        for said in [nil, Self.track(playing: false)] {
            let player = Player(said)
            player.pause.listen(true)
            // The user starts it while the tune plays.
            player.said = Self.track(playing: true)
            player.pause.listen(false)
            await settle()
            #expect(player.told.isEmpty)
        }
    }

    @Test(arguments: [nil, track(playing: false, app: "com.example.other")])
    func anotherPlayerIsNotStarted(said: NowPlayingContent?) async {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        player.said = said
        player.pause.listen(false)
        await settle()
        #expect(player.told == [.pause])
    }

    @Test func anotherTrackInTheSameAppStaysPaused() {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        var other = Self.track(playing: false)
        other.title = "Summer"
        player.said = other
        player.pause.goOn()
        #expect(player.told == [.pause])
    }

    @Test func returningToThePausedTrackDoesNotUndoAChoice() {
        var other = Self.track(playing: false)
        other.album = "Another album"
        for choice in [other, Self.track(playing: false, app: "another"), Self.track(playing: true)] {
            let player = Player(Self.track(playing: true))
            player.pause.listen(true)
            player.said = Self.track(playing: false)
            player.said = choice
            player.said = Self.track(playing: false)
            player.pause.goOn()
            #expect(player.told == [.pause])
        }
    }

    @Test func aRestartResumesOnlyTheSamePausedTrackOnce() {
        let paused = Self.track(playing: false)
        for back in [paused, Self.track(playing: true), Self.track(playing: false, app: "another")] {
            let player = Player(Self.track(playing: true))
            player.pause.listen(true)
            player.said = paused
            player.pause.report = .restarting
            player.pause.listen(false)
            player.pause.goOn()
            #expect(player.told == [.pause])
            player.said = back
            player.said = paused
            player.pause.goOn()
            let expected: [MediaCommand] = back == paused ? [.pause, .play] : [.pause]
            #expect(player.told == expected)
        }
    }

    /// The helper went before it could pause the player. The music never stopped, so there is nothing to go on with, and a
    /// pause much later is the user's own.
    @Test func musicThatNeverPausedIsLeftAloneAfterARestart() {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        player.pause.report = .restarting
        player.pause.goOn()
        player.said = Self.track(playing: true)
        player.said = Self.track(playing: false)
        #expect(player.told == [.pause])
        player.said = Self.track(playing: true)
        player.pause.listen(true)
        #expect(player.told == [.pause, .pause])
    }

    @Test func aLongOutageGivesUpTheResume() {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        player.pause.report = .restarting
        player.pause.goOn()
        player.pause.report = .unknown
        player.said = Self.track(playing: false)
        #expect(player.told == [.pause])
    }

    /// Nothing runs any more after the breath.
    @Test func whenLiltQuitsItGoesOnAtOnceAndOnlyOnce() async {
        let player = Player(Self.track(playing: true))
        player.pause.listen(true)
        player.pause.listen(false)
        player.pause.goOn()
        #expect(player.told == [.pause, .play])
        await settle()
        #expect(player.told == [.pause, .play])
    }
}
