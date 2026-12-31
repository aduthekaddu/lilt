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

    /// The first drawings of a line, in seconds from now.
    private func drawings(_ content: ActivityContent, pixel: Double = 0.5, from start: Double = 0) -> [Double] {
        guard let line = content.progressLine else { return [] }
        return sequence(first: now + start) { line.nextDrawing(after: $0, width: 300, pixel: pixel) }.prefix(6).map { $0.timeIntervalSince(now) }
    }

    /// Each drawing moves the line by at least a pixel. Whole seconds, so it shares its wake-ups with a timer's ring.
    @Test func theLineIsDrawnNoMoreOftenThanItMoves() {
        #expect(drawings(song(playing: true)) == [0, 1, 2, 3, 4, 5])
        #expect(drawings(song(playing: true), from: 0.5) == [0.5, 1, 2, 3, 4, 5])
        let focus = ActivityContent.timer(TimerContent(label: "Focus", duration: 1500, endsAt: now + 1500))
        #expect(drawings(focus) == [0, 3, 6, 9, 12, 15])
        // A display that is not Retina has pixels twice the size.
        #expect(drawings(focus, pixel: 1) == [0, 5, 10, 15, 20, 25])
        #expect(drawings(song(playing: false)) == [0])
        #expect(drawings(song(playing: true, rate: 0)) == [0])
        #expect(drawings(.generic(GenericContent(title: "Build", symbol: "hammer", progress: 0.4))) == [0])
    }

    /// Dates are not exact, and one drawn again at the same moment would never end.
    @Test func everyDrawingIsLaterThanTheLast() throws {
        for third in 1...300 {
            let start = now + Double(third) / 3
            let line = try #require(ActivityContent.nowPlaying(NowPlayingContent(title: "Song", artist: "", isPlaying: true, duration: 200, elapsed: 0, elapsedAnchor: start, rate: 1)).progressLine)
            let dates = Array(sequence(first: start) { line.nextDrawing(after: $0, width: 300, pixel: 0.5) }.prefix(300))
            #expect(dates.count == 201)
            #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) > 0.9 })
        }
    }

    /// Players do not always say that a song is over.
    @Test func nothingIsDrawnOnceTheLineHasArrived() {
        #expect(drawings(song(playing: true, elapsed: 198.5)) == [0, 1, 2])
        #expect(drawings(song(playing: true, elapsed: 198.5), from: 500) == [500])
        #expect(drawings(song(playing: true, elapsed: 200)) == [0])
    }

    /// The ring and the time left count whole seconds down to the end.
    @Test func aTimerOfPartOfASecondTicksWithItsRing() throws {
        let tea = TimerContent(label: "Tea", duration: 120.5, endsAt: now + 120.5)
        let ring = try #require(tea.beat)
        #expect(ring == now - 0.5)
        #expect(drawings(.timer(tea)) == [0, 0.5, 1.5, 2.5, 3.5, 4.5])
        #expect(ActivityContent.timer(tea).progressLine?.share(at: now + 60.25) == 0.5)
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
