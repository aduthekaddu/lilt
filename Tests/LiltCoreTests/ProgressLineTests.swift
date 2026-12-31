import Foundation
import Testing
@testable import LiltCore

/// The line under the closed island: what it shows, how often it is drawn, and the room it takes.
struct ProgressLineTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

    private func song(playing: Bool, elapsed: Double = 50, duration: Double? = 200, rate: Double = 1) -> ActivityContent {
        .nowPlaying(NowPlayingContent(title: "Song", artist: "", isPlaying: playing, duration: duration, elapsed: elapsed, elapsedAnchor: now, rate: rate))
    }

    @Test func aSongMovesWithItsClockAndStopsWhenPaused() throws {
        let playing = try #require(song(playing: true).progressLine)
        #expect(playing.share(at: now) == 0.25)
        #expect(playing.share(at: now + 50) == 0.5)
        #expect(playing.share(at: now + 1000) == 1)
        let paused = try #require(song(playing: false).progressLine)
        #expect(paused.share(at: now + 50) == 0.25)
    }

    @Test func whatHasNoLengthHasNoLine() {
        #expect(song(playing: true, duration: nil).progressLine == nil)
        #expect(song(playing: true, duration: 0).progressLine == nil)
        #expect(ActivityContent.generic(GenericContent(title: "Build", symbol: "hammer")).progressLine == nil)
        #expect(ActivityContent.generic(GenericContent(title: "Build", symbol: "hammer", progress: 0.4)).progressLine?.share(at: now) == 0.4)
    }

    @Test func aTimerHasALineUntilItIsOver() throws {
        func line(_ phase: TimerContent.Phase) -> ProgressLine? { ActivityContent.timer(TimerContent(label: "Tea", duration: 100, phase: phase)).progressLine }
        #expect(try #require(line(.running(endsAt: now + 75))).share(at: now) == 0.25)
        #expect(try #require(line(.running(endsAt: now + 75))).share(at: now + 25) == 0.5)
        #expect(try #require(line(.paused(remaining: 25))).share(at: now + 90) == 0.75)
        #expect(line(.finished) == nil)
        #expect(line(.stopped(remaining: 25)) == nil)
    }

    /// Each drawing moves the line by at least half a point, a pixel. Whole seconds, so it shares its wake-ups with a timer's ring.
    @Test func theLineIsDrawnNoMoreOftenThanItMoves() throws {
        #expect(song(playing: true).progressLine?.beat(width: 300) == 1)
        let focus = try #require(ActivityContent.timer(TimerContent(label: "Focus", duration: 1500, endsAt: now + 1500)).progressLine)
        #expect(focus.beat(width: 300) == 3)
        #expect(song(playing: false).progressLine?.beat(width: 300) == nil)
        #expect(song(playing: true, rate: 0).progressLine?.beat(width: 300) == nil)
        #expect(ActivityContent.generic(GenericContent(title: "Build", symbol: "hammer", progress: 0.4)).progressLine?.beat(width: 300) == nil)
    }

    /// The hardware notch would cover a line inside its own height.
    @Test func theClosedIslandGrowsForALineAndForNothingElse() {
        let timer = Activity(id: "t", source: "timer", priority: .active, content: .timer(TimerContent(label: "Tea", duration: 100, endsAt: now + 75)), startedAt: now)
        let radio = Activity(id: "r", source: "nowplaying", priority: .active, content: song(playing: true, duration: nil), startedAt: now)
        let plain = IslandLayout(notch: notch), lined = IslandLayout(notch: notch, showsProgressLine: true)
        func height(_ layout: IslandLayout, _ presentation: Presentation) -> Double { layout.geometry(for: presentation).height }
        #expect(height(plain, .compact(primary: timer, secondary: nil)) == 32)
        #expect(height(lined, .compact(primary: timer, secondary: nil)) == 32 + IslandLayout.progressLineRoom)
        #expect(height(lined, .compact(primary: radio, secondary: nil)) == 32)
        #expect(height(lined, .dormant) == height(plain, .dormant))
        #expect(height(lined, .peek(timer)) == height(plain, .peek(timer)))
    }
}
