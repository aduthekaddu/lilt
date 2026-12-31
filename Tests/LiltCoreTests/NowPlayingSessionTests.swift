import Foundation
import Testing
@testable import LiltCore

@Suite("Now Playing session")
struct NowPlayingSessionTests {
    private static let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private func at(_ seconds: TimeInterval) -> Date { Self.at(seconds) }

    private func track(_ title: String, playing: Bool = true) -> NowPlayingContent {
        NowPlayingContent(title: title, artist: "Artist", isPlaying: playing, elapsedAnchor: Self.t0)
    }

    /// Drives a session and keeps its timers the way `NowPlayingSource` does.
    private struct Harness {
        var session = NowPlayingSession()
        var timers: [NowPlayingSession.Deadline: Date] = [:]
        var actions: [NowPlayingSession.Action] = []
        var launches = 0
        var ends = 0

        init() {
            send(.start, at: NowPlayingSessionTests.t0)
            send(.launched, at: NowPlayingSessionTests.t0)
        }

        mutating func send(_ input: NowPlayingSession.Input, at now: Date) {
            let produced = session.handle(input, at: now)
            actions += produced
            for action in produced {
                switch action {
                case .schedule(let deadline, let date): timers[deadline] = date
                case .cancel(let deadline): timers[deadline] = nil
                case .launchHelper: launches += 1
                case .end: ends += 1
                case .show, .endArtworkHold: break
                }
            }
        }

        /// Fires the timer for `deadline` at `now`, which may be before it is due.
        mutating func fire(_ deadline: NowPlayingSession.Deadline, at now: Date) {
            guard timers.removeValue(forKey: deadline) != nil else {
                Issue.record("no timer for \(deadline)")
                return
            }
            send(.timerFired(deadline), at: now)
        }
    }

    // MARK: - What the user wants to hear of

    private func track(_ title: String, from app: String, playing: Bool = true) -> NowPlayingContent {
        NowPlayingContent(title: title, artist: "Artist", sourceBundleID: app, isPlaying: playing, elapsedAnchor: Self.t0)
    }

    @Test func anIgnoredAppNeverShows() {
        var h = Harness()
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(0))
        h.send(.state(track("Video", from: "browser")), at: at(1))
        #expect(h.session.current == nil && h.timers.isEmpty)
        #expect(!h.actions.contains { if case .show = $0 { true } else { false } })
        h.send(.state(track("Song", from: "music")), at: at(2))
        #expect(h.session.current?.title == "Song")
        // The buttons would reach the browser now, so a song that is over is not left there with them.
        h.send(.state(track("Video", from: "browser")), at: at(3))
        #expect(h.session.current == nil && h.ends == 1)
    }

    /// Whoever pauses the music has to find it again, also when the island has let it go.
    @Test func whatAPlayerSaidLastOutlivesItsPlaceOnTheIsland() {
        var h = Harness()
        h.send(.state(track("A", playing: false)), at: at(1))
        h.fire(.presence, at: at(1 + NowPlayingRules().pausedLinger))
        #expect(h.session.current == nil && h.session.reported?.title == "A")
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(30))
        h.send(.state(track("B", from: "browser")), at: at(31))
        #expect(h.session.current == nil && h.session.reported?.title == "B")
        h.send(.empty, at: at(32))
        #expect(h.session.reported == nil)
    }

    @Test func ignoringTheAppThatPlaysHidesItAtOnceAndTakingItBackShowsIt() {
        var h = Harness()
        h.send(.state(track("Video", from: "browser")), at: at(1))
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(2))
        #expect(h.ends == 1 && h.session.current == nil)
        h.send(.state(track("Next video", from: "browser")), at: at(3))
        h.send(.rules(NowPlayingRules()), at: at(4))
        #expect(h.session.current?.title == "Next video")
        // Nothing comes back that has ended in the meantime.
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(5))
        h.send(.empty, at: at(6))
        h.send(.rules(NowPlayingRules()), at: at(7))
        #expect(h.session.current == nil)
    }

    @Test func ignoringAnotherAppLeavesTheMusicAlone() {
        var h = Harness()
        h.send(.state(track("Song", from: "music")), at: at(1))
        let before = h.actions.count
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(2))
        #expect(h.actions.count == before && h.session.current?.title == "Song")
        // A player that has no name cannot be ignored by it.
        h.send(.state(track("Unnamed")), at: at(3))
        #expect(h.session.current?.title == "Unnamed")
    }

    @Test func anotherAppOnTheListLeavesAPausedTrackItsTime() {
        var h = Harness()
        h.send(.state(track("Song", from: "music", playing: false)), at: at(0))
        h.send(.rules(NowPlayingRules(ignored: ["browser"])), at: at(19))
        #expect(h.timers[.presence] == at(20))
    }

    @Test func aPausedTrackStaysAsLongAsTheUserWants() {
        var h = Harness()
        h.send(.rules(NowPlayingRules(pausedLinger: 60)), at: at(0))
        h.send(.state(track("Song", playing: false)), at: at(1))
        #expect(h.timers[.presence] == at(61))
        // Changed while it waits, it counts from the change.
        h.send(.rules(NowPlayingRules(pausedLinger: 300)), at: at(10))
        #expect(h.timers[.presence] == at(310))
        // "Right away" still sits out the moment that players pause for between two tracks.
        h.send(.rules(NowPlayingRules(pausedLinger: 0)), at: at(20))
        #expect(h.timers[.presence] == at(21.5))
        h.fire(.presence, at: at(21.5))
        #expect(h.ends == 1)
    }

    // MARK: - Presence and the helper

    @Test func stateEmptyStateNeverEnds() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.empty, at: at(10))
        #expect(h.timers[.presence] == at(11.5))
        h.send(.state(track("Two")), at: at(10.5))
        #expect(h.timers[.presence] == nil)
        #expect(h.ends == 0)
        #expect(h.session.current?.title == "Two")
        // The new track while playing peeks; the island decides whether it can.
        #expect(h.actions.last == .show(track("Two"), peek: .always))
    }

    @Test func gapWithNothingAfterEndsAtTheGrace() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.empty, at: at(10))
        h.fire(.presence, at: at(11.5))
        #expect(h.ends == 1)
        #expect(h.session.current == nil)
        #expect(h.timers[.presence] == nil)
    }

    @Test func earlyTimerWaitsOutTheRemainder() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.empty, at: at(10))
        h.fire(.presence, at: at(11.25))
        #expect(h.ends == 0)
        #expect(h.timers[.presence] == at(11.5))
        h.fire(.presence, at: at(11.5))
        #expect(h.ends == 1)
    }

    @Test func pausedPlayerEndsAfterTheLinger() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.state(track("One", playing: false)), at: at(5))
        #expect(h.actions.last == .show(track("One", playing: false), peek: .none))
        #expect(h.timers[.presence] == at(25))
        h.fire(.presence, at: at(25))
        #expect(h.ends == 1)
        // Playing again after it was let go starts afresh.
        h.send(.state(track("One")), at: at(30))
        #expect(h.actions.last == .show(track("One"), peek: .always))
    }

    @Test func resumingPeeksOnlyIfAbsent() {
        var h = Harness()
        h.send(.state(track("One", playing: false)), at: at(1))
        h.send(.state(track("One")), at: at(2))
        #expect(h.actions.last == .show(track("One"), peek: .ifAbsent))
        #expect(h.timers[.presence] == nil)
    }

    @Test func stopCancelsEverything() {
        var h = Harness()
        h.send(.state(track("One", playing: false)), at: at(1))
        h.send(.helperDied, at: at(2))
        #expect(Set(h.timers.keys) == [.presence, .stale, .restart])
        h.send(.stop, at: at(3))
        #expect(h.timers.isEmpty)
        #expect(h.ends == 1)
        #expect(!h.session.isRunning)
        // Anything still queued from the helper or a timer is ignored.
        let count = h.actions.count
        h.send(.state(track("Two")), at: at(4))
        h.send(.empty, at: at(4))
        h.send(.helperDied, at: at(4))
        h.send(.timerFired(.restart), at: at(60))
        #expect(h.actions.count == count)
        #expect(h.session.current == nil)
    }

    @Test func repeatedDeathsKeepTheFirstStaleDeadline() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.helperDied, at: at(10))
        #expect(h.timers[.stale] == at(15))
        h.fire(.restart, at: at(11))
        h.send(.launched, at: at(11))
        h.send(.helperDied, at: at(12))
        h.fire(.restart, at: at(14))
        h.send(.launched, at: at(14))
        h.send(.helperDied, at: at(14.5))
        #expect(h.timers[.stale] == at(15))
        h.fire(.stale, at: at(15))
        #expect(h.ends == 1)
        #expect(h.session.current == nil)
    }

    @Test func aReportFromTheRestartedHelperClearsTheStaleDeadline() {
        var h = Harness()
        h.send(.state(track("One")), at: at(1))
        h.send(.helperDied, at: at(10))
        h.fire(.restart, at: at(11))
        h.send(.launched, at: at(11))
        h.send(.state(track("One")), at: at(11.2))
        #expect(h.timers[.stale] == nil)
        // Same track, still playing: an update, not a peek.
        #expect(h.actions.last == .show(track("One"), peek: .none))
        #expect(h.ends == 0)
    }

    @Test func restartsBackOffUntilAHelperLastsAWhile() {
        var h = Harness()
        var delays: [TimeInterval] = []
        var now: TimeInterval = 0
        for _ in 0..<8 {
            h.send(.helperDied, at: at(now))
            guard let due = h.timers[.restart] else { break }
            delays.append(due.timeIntervalSince(at(now)))
            now = due.timeIntervalSince(Self.t0)
            h.fire(.restart, at: at(now))
            h.send(.launched, at: at(now))
        }
        #expect(delays == [1, 2, 4, 8, 16, 32, 60, 60])
        h.send(.helperDied, at: at(now + 31))
        #expect(h.timers[.restart] == at(now + 32))
    }

    @Test func aFailedLaunchRetriesWithBackoff() {
        var h = Harness()
        h.send(.launchFailed, at: at(0))
        #expect(h.timers[.restart] == at(1))
        h.fire(.restart, at: at(1))
        #expect(h.launches == 2)
        h.send(.launchFailed, at: at(1))
        #expect(h.timers[.restart] == at(3))
    }
}

@Suite("Now Playing artwork hold")
struct NowPlayingArtworkHoldTests {
    private static let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func track(_ title: String, player: String?) -> NowPlayingContent {
        NowPlayingContent(title: title, artist: "Artist", sourceBundleID: player, isPlaying: true, elapsedAnchor: Self.t0, artworkID: title)
    }

    private func session(playing content: NowPlayingContent) -> NowPlayingSession {
        var session = NowPlayingSession()
        _ = session.handle(.start, at: Self.t0)
        _ = session.handle(.state(content), at: Self.t0)
        return session
    }

    @Test func aTrackChangeInTheSamePlayerHolds() {
        let session = session(playing: track("One", player: "com.apple.Music"))
        #expect(session.holdsPreviousArtwork(for: track("Two", player: "com.apple.Music")))
        // A bridge that cannot name the player reports none for both.
        #expect(self.session(playing: track("One", player: nil)).holdsPreviousArtwork(for: track("Two", player: nil)))
    }

    @Test func aDifferentPlayerDoesNotHold() {
        let session = session(playing: track("One", player: "com.apple.Music"))
        #expect(!session.holdsPreviousArtwork(for: track("Two", player: "com.spotify.client")))
        #expect(!session.holdsPreviousArtwork(for: track("Two", player: nil)))
        #expect(!self.session(playing: track("One", player: nil)).holdsPreviousArtwork(for: track("Two", player: "com.apple.Music")))
    }

    @Test func nothingHoldsAfterAnEmptyReport() {
        var session = session(playing: track("One", player: "com.apple.Music"))
        _ = session.handle(.empty, at: Self.t0.addingTimeInterval(1))
        // Still in the grace period: the activity stays, but its cover is not carried over.
        #expect(session.current != nil)
        #expect(!session.holdsPreviousArtwork(for: track("Two", player: "com.apple.Music")))
        // Once a state arrives, the next track change in that player holds again.
        _ = session.handle(.state(track("Two", player: "com.apple.Music")), at: Self.t0.addingTimeInterval(1.2))
        #expect(session.holdsPreviousArtwork(for: track("Three", player: "com.apple.Music")))
    }

    // From review: cover A, then a same-player track B whose artwork has not arrived, then empty.
    @Test func anEmptyReportEndsAHoldAtOnce() {
        var session = session(playing: track("A", player: "com.apple.Music"))
        var hold = ArtworkHold()
        hold.want("A", available: true, now: Self.t0)
        let b = track("B", player: "com.apple.Music")
        hold.want(b.artworkID, available: false, now: Self.t0.addingTimeInterval(1), holdPrevious: session.holdsPreviousArtwork(for: b))
        _ = session.handle(.state(b), at: Self.t0.addingTimeInterval(1))
        #expect(hold.face == .artwork("A") && hold.deadline != nil)
        let actions = session.handle(.empty, at: Self.t0.addingTimeInterval(1.2))
        #expect(actions.contains(.endArtworkHold))
        for action in actions where action == .endArtworkHold { hold.endHold() }
        #expect(hold.face == .placeholder && hold.deadline == nil)
        // B's cover arriving afterwards still shows.
        hold.arrived("B")
        #expect(hold.face == .artwork("B"))
    }

    @Test func endingAHoldLeavesARealCoverAlone() {
        var hold = ArtworkHold()
        hold.want("A", available: true, now: Self.t0)
        hold.endHold()
        #expect(hold.face == .artwork("A"))
    }

    @Test func aFreshSessionNeverHolds() {
        var session = NowPlayingSession()
        _ = session.handle(.start, at: Self.t0)
        #expect(!session.holdsPreviousArtwork(for: track("One", player: "com.apple.Music")))
    }
}
