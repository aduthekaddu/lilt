import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// A `TimelineView` whose last moment is over while it is on screen lays out at the display's rate from then on.
@MainActor
@Suite("Timelines that come to an end", .serialized)
struct TimelineEndTests {
    private final class Counted: NSHostingView<AnyView> {
        var passes = 0
        override func layout() {
            passes += 1
            super.layout()
        }
    }

    /// How often `view` lays out in the half second after its timeline is over.
    private func passes(_ view: some View, over end: Date) async -> Int {
        let host = Counted(rootView: AnyView(view.environment(\.displayScale, 2)))
        let panel = IslandPanel(frame: NSRect(x: -30_000, y: -30_000, width: 200, height: 40))
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow + 0.3))
        let before = host.passes
        #expect(before > 0)
        try? await Task.sleep(for: .seconds(0.5))
        return host.passes - before
    }

    @Test func aCountdownThatIsOverDrawsNothing() async {
        let end = Date() + 0.6
        let content = GenericContent(title: "Tea", symbol: "timer", countdownTo: end)
        let activity = Activity(id: "tea", source: "external:x", priority: .active, content: .generic(content), startedAt: Date())
        #expect(await passes(CompactTrailing(activity: activity, stage: .compact), over: end) < 5)
    }

    /// SwiftUI goes through a list of moments more than once.
    @Test func theMomentsStayAsTheyWere() {
        let moments = [Date.distantPast, Date(timeIntervalSinceReferenceDate: 10)].thenNever
        for _ in 1...2 { #expect(Array(moments) == [.distantPast, Date(timeIntervalSinceReferenceDate: 10), .distantFuture]) }
    }

    /// A player that says nothing new once its song is over.
    @Test func aLineThatHasArrivedDrawsNothing() async throws {
        let now = Date()
        let song = NowPlayingContent(title: "Golden Hour", artist: "The Paper Lanterns", album: "Low Sun", sourceBundleID: nil, isPlaying: true,
                                     duration: 200, elapsed: 199.4, elapsedAnchor: now, artworkID: nil)
        let drawings = ProgressDrawings(line: try #require(ActivityContent.nowPlaying(song).progressLine), width: 200, pixel: 0.5)
        #expect(await passes(TimelineView(drawings) { Text($0.date, format: .dateTime.second()) }, over: now + 1) < 5)
    }
}
