import Foundation
import Testing
@testable import LiltCore

@Suite("Now Playing presence")
struct NowPlayingPresenceTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func playing() -> NowPlayingPresence {
        var presence = NowPlayingPresence()
        presence.received(playing: true, at: t0)
        return presence
    }

    /// The ticks at each time (in seconds after `t0`) that said the activity should end.
    private func endings(_ presence: inout NowPlayingPresence, at times: [TimeInterval]) -> [TimeInterval] {
        times.filter { presence.tick(at: at($0)) }
    }

    @Test func playingNeverEnds() {
        var presence = playing()
        #expect(presence.deadline == nil)
        let ended = endings(&presence, at: [1, 60, 3_600])
        #expect(ended.isEmpty)
    }

    @Test func stateWithinTheGraceKeepsTheActivity() {
        var presence = playing()
        presence.receivedEmpty(at: at(10))
        let beforeState = endings(&presence, at: [10.5, 11])
        presence.received(playing: true, at: at(11.2))
        let afterState = endings(&presence, at: [11.5, 12, 60])
        #expect(beforeState.isEmpty)
        #expect(afterState.isEmpty)
        #expect(presence.deadline == nil)
        #expect(presence.isShown)
    }

    @Test func emptyWithNothingAfterEndsAtTheGrace() {
        var presence = playing()
        presence.receivedEmpty(at: at(10))
        #expect(presence.deadline == at(11.5))
        // It ends once, exactly when the grace runs out.
        let ended = endings(&presence, at: [11, 11.49, 11.5, 12])
        #expect(ended == [11.5])
        #expect(!presence.isShown)
    }

    @Test func repeatedEmptiesDoNotExtendTheGrace() {
        var presence = playing()
        presence.receivedEmpty(at: at(10))
        presence.receivedEmpty(at: at(10.8))
        presence.receivedEmpty(at: at(11.4))
        #expect(presence.deadline == at(11.5))
        let ended = endings(&presence, at: [11.45, 11.5])
        #expect(ended == [11.5])
    }

    @Test func pausedPlayerEndsAfterTwentySeconds() {
        var presence = playing()
        presence.received(playing: false, at: at(5))
        let ended = endings(&presence, at: [10, 24.9, 25])
        #expect(ended == [25])
    }

    @Test func resumingWithinTheLingerKeepsIt() {
        var presence = playing()
        presence.received(playing: false, at: at(5))
        presence.received(playing: true, at: at(20))
        let ended = endings(&presence, at: [25, 600])
        #expect(ended.isEmpty)
    }

    @Test func emptyCannotOutlastAPausedDeadline() {
        var presence = playing()
        presence.received(playing: false, at: at(0))
        presence.receivedEmpty(at: at(19.5))
        #expect(presence.deadline == at(20))
    }

    @Test func playingStateAfterTheGraceButBeforeTheTickKeepsIt() {
        var presence = playing()
        presence.receivedEmpty(at: at(10))
        // The deadline (11.5) has passed, but its tick has not run yet.
        presence.received(playing: true, at: at(11.75))
        let ended = endings(&presence, at: [11.8, 60])
        #expect(ended.isEmpty)
        #expect(presence.deadline == nil)
        #expect(presence.isShown)
    }

    @Test func pausedStateAfterTheGraceButBeforeTheTickLingers() {
        var presence = playing()
        presence.receivedEmpty(at: at(10))
        presence.received(playing: false, at: at(11.75))
        #expect(presence.deadline == at(31.75))
        let ended = endings(&presence, at: [11.8, 31.7, 31.75])
        #expect(ended == [31.75])
    }

    @Test func emptyBeforeAnyStateDoesNothing() {
        var presence = NowPlayingPresence()
        presence.receivedEmpty(at: t0)
        #expect(presence.deadline == nil)
        let ended = endings(&presence, at: [2, 30])
        #expect(ended.isEmpty)
    }
}
