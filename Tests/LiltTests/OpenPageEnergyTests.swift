import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The open Now Playing page, hosted off screen, while a track plays.
///
/// The scrubber's clock is the only thing that should move, and only once a second. Writing the
/// timeline's date back into the scrubber used to rebuild it on every delivery, and that rebuild
/// started the schedule again, so the clock ran about thirty times a second. The page, the title,
/// the cover and the bars did not rebuild with it. The window is never ordered front. Bars are
/// still, so their display link is not part of the count. `face` is the scrubber drawing, `clock`
/// is the timeline delivering a date.
@MainActor
@Suite("Open page energy")
struct OpenPageEnergyTests {
    /// Long enough for a one-second clock to deliver, short of a second display-rate run.
    private static let window: TimeInterval = 1.6

    @Test func aPlayingPageTicksOnceASecond() async {
        let host = OpenPageHost(playing: true, title: "Spring Constant")
        defer { host.close() }
        await host.settle()
        host.meter.zero()
        await host.watchTheClock(Self.window)
        let meter = host.meter
        let note = Comment(rawValue: "page \(meter.page) line \(meter.line) scrubber \(meter.scrubber) face \(meter.face) clock \(meter.clock) cover \(meter.cover) bars \(meter.bars)")
        #expect(meter.clock >= 1, "The clock did not run. \(note)")
        #expect(meter.clock <= 4, "The clock ran faster than once a second. \(note)")
        #expect(meter.face <= 6, "The scrubber redrew with the clock. \(note)")
        #expect(meter.scrubber <= 4, "The scrubber body ran with the clock. \(note)")
        #expect(meter.page <= 2, "The open page body ran while the clock ticked. \(note)")
        #expect(meter.line <= 4, "The title was measured while the clock ticked. \(note)")
        #expect(meter.cover <= 2, "The cover was redrawn while the clock ticked. \(note)")
        #expect(meter.bars <= 2, "The bars were updated while the clock ticked. \(note)")
    }

    @Test func aPausedPageDoesNotTick() async {
        let host = OpenPageHost(playing: false, title: "Spring Constant")
        defer { host.close() }
        await host.settle()
        host.meter.zero()
        await host.pump(Self.window)
        let meter = host.meter
        let note = Comment(rawValue: "page \(meter.page) line \(meter.line) scrubber \(meter.scrubber) face \(meter.face) clock \(meter.clock) cover \(meter.cover) bars \(meter.bars)")
        #expect(meter.clock == 0, note)
        #expect(meter.face == 0, note)
        #expect(meter.scrubber == 0, note)
        #expect(meter.page == 0, note)
        #expect(meter.cover == 0, note)
        #expect(meter.bars == 0, note)
    }

    /// A long title keeps its own scroll. That scroll must not speed the scrubber's clock, and
    /// it must not rebuild the page. An offscreen window may not run the ease, so this checks
    /// the clock rather than counting scroll frames.
    @Test func aScrollingTitleDoesNotSpeedTheClock() async {
        let host = OpenPageHost(playing: true, title: "Interruptible Transitions (Extended Mix)", width: 240)
        defer { host.close() }
        await host.settle()
        host.meter.zero()
        await host.watchTheClock(Self.window)
        let meter = host.meter
        let note = Comment(rawValue: "page \(meter.page) line \(meter.line) scrubber \(meter.scrubber) face \(meter.face) clock \(meter.clock) cover \(meter.cover) bars \(meter.bars)")
        #expect(meter.clock >= 1, note)
        #expect(meter.clock <= 6, note)
        #expect(meter.scrubber <= 4, note)
        #expect(meter.page <= 2, note)
        #expect(meter.cover <= 2, note)
        #expect(meter.bars <= 2, note)
    }
}

@Suite("Scrubber drag")
struct ScrubberDragTests {
    @Test func aPauseClearsThePreviewAndTheReleaseStillSeeks() {
        var drag = ScrubberDrag()
        drag.moved(to: 0.4)
        #expect(drag.fraction == 0.4)
        #expect(drag.open)
        drag.playStateChanged()
        #expect(drag.fraction == nil)
        #expect(drag.open)
        #expect(drag.release(at: 50, width: 200, duration: 200) == 50)
        drag.ended()
        #expect(!drag.open)
        #expect(drag.release(at: 80, width: 200, duration: 214) == nil)
    }

    @Test func aDurationOfZeroDropsTheDrag() {
        var drag = ScrubberDrag()
        drag.moved(to: 1.4)
        #expect(drag.fraction == 1)
        drag.ended()
        #expect(drag.fraction == nil)
        #expect(!drag.open)
        #expect(drag.release(at: 10, width: 0, duration: 214) == nil)
        drag.moved(to: 0.25)
        #expect(drag.release(at: 10, width: 40, duration: 0) == nil)
    }
}

/// `NowPlayingExpanded` in a window that stays off screen. No controller, so no outside-click monitor.
@MainActor
private final class OpenPageHost {
    let meter = RenderMeter()
    let window: NSWindow
    let hosting: NSHostingView<MeteredOpenPage>
    private let artwork = ArtworkProvider()

    init(playing: Bool, title: String, width: CGFloat = 380) {
        let now = Date()
        let content = NowPlayingContent(
            title: title, artist: "The Dampers", isPlaying: playing,
            duration: 214, elapsed: 12, elapsedAnchor: now, rate: 1)
        let activity = Activity(
            id: "nowplaying", source: "nowplaying", priority: playing ? .active : .ambient,
            content: .nowPlaying(content), startedAt: now)
        let root = MeteredOpenPage(activity: activity, content: content, meter: meter, artwork: artwork, width: width)
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: width + 40, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = hosting
        hosting.frame = window.contentView?.bounds ?? .zero
        hosting.layoutSubtreeIfNeeded()
        self.window = window
        self.hosting = hosting
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func settle() async { await pump(0.45) }

    /// Returns how often the main thread was free to look.
    @discardableResult
    func pump(_ seconds: TimeInterval) async -> Int {
        let end = Date().addingTimeInterval(seconds)
        var looks = 0
        while Date() < end {
            let slice = min(0.05, end.timeIntervalSinceNow)
            if slice <= 0 { break }
            try? await Task.sleep(for: .seconds(slice))
            looks += 1
        }
        return looks
    }

    /// Pumps for `seconds`. Another test can hold the main thread for all of that time, so a clock
    /// that has not ticked then gets the looks it missed.
    func watchTheClock(_ seconds: TimeInterval) async {
        let missed = Int(seconds / 0.05) - (await pump(seconds))
        await until(looks: max(0, missed), every: .milliseconds(50)) { meter.clock > 0 }
    }
}

private struct MeteredOpenPage: View {
    let activity: Activity
    let content: NowPlayingContent
    let meter: RenderMeter
    let artwork: ArtworkProvider
    var width: CGFloat = 380

    var body: some View {
        NowPlayingExpanded(activity: activity, content: content)
            .environment(\.renderMeter, meter)
            .environment(\.islandMotion, MotionSystem(preset: .lively, reduceMotion: false))
            .environment(\.visualizerMode, .still)
            .environment(\.artwork, artwork)
            .frame(width: width, height: 200, alignment: .top)
    }
}
