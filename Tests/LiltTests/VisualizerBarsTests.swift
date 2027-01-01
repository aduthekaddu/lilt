import AppKit
import SwiftUI
import Testing
@testable import Lilt

/// Playing bars run a display link, which keeps its target alive. Closing their window or taking
/// them out of it must end both.
@MainActor
@Suite("Visualizer bars")
struct VisualizerBarsTests {
    enum Teardown: CaseIterable {
        case windowReleased, windowClosed, contentRemoved, swiftUIDropsTheBars
    }

    @Test(arguments: Teardown.allCases)
    func playingBarsGoAwayWithTheirView(_ teardown: Teardown) async throws {
        _ = NSApplication.shared
        weak var bars: VisualizerView?
        var window: NSWindow?
        try autoreleasepool {
            let hosting = NSHostingView(rootView: AnyView(
                VisualizerBars(isPlaying: true, color: .white).environment(\.visualizerMode, .ticked).frame(width: 18, height: 14)))
            let shown = SeenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 60, height: 40),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
            shown.isReleasedWhenClosed = false
            shown.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            bars = try #require(find(in: hosting))
            #expect(bars?.isTicking == true)
            switch teardown {
            case .windowReleased: break
            case .windowClosed: shown.close()
            case .contentRemoved:
                shown.contentView = nil
                window = shown
            case .swiftUIDropsTheBars:
                hosting.rootView = AnyView(EmptyView())
                hosting.layoutSubtreeIfNeeded()
                window = shown
            }
        }
        await until { bars == nil }
        #expect(bars == nil)
        window?.close()
    }

    /// Behind the lock screen, or under another window, nobody sees them move.
    @Test func coveredBarsStandStill() throws {
        let window = SeenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 60, height: 40),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bars = VisualizerView(frame: NSRect(x: 0, y: 0, width: 18, height: 14))
        window.contentView = bars
        bars.update(isPlaying: true, color: .white, mode: .ticked, tintEase: nil)
        #expect(bars.isTicking)
        window.isSeen = false
        #expect(!bars.isTicking)
        window.isSeen = true
        #expect(bars.isTicking)
        window.contentView = nil
        #expect(!bars.isTicking)
    }

    /// These are moved by the window server, which goes on under a window that covers them.
    @Test func coveredSmoothBarsStandStillToo() {
        let window = SeenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 60, height: 40),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bars = VisualizerView(frame: NSRect(x: 0, y: 0, width: 18, height: 14))
        window.contentView = bars
        bars.update(isPlaying: true, color: .white, mode: .smooth, tintEase: nil)
        #expect(bars.isDancing)
        window.isSeen = false
        #expect(!bars.isDancing)
        window.isSeen = true
        #expect(bars.isDancing)
    }

    /// What listens and what draws must both be over within half a second of a pause.
    @Test func liveBarsListenOnlyWhileTheyDance() async throws {
        let window = SeenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 60, height: 40),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let ear = StillEar(), listener = SoundListener(ear: ear, leave: SoundLeave()), bars = VisualizerView(frame: NSRect(x: 0, y: 0, width: 18, height: 14))
        window.contentView = bars
        func update(isPlaying: Bool, player: String = "com.apple.Music") {
            bars.update(isPlaying: isPlaying, color: .white, mode: .live, tintEase: nil, player: player, listener: listener)
        }
        update(isPlaying: false)
        #expect(!bars.isTicking && !listener.isListening)
        update(isPlaying: true)
        #expect(bars.isTicking && listener.isListening && ear.players == ["com.apple.Music"])
        // Another player with the same bars.
        update(isPlaying: true, player: "com.apple.Safari")
        #expect(ear.players == ["com.apple.Music", "com.apple.Safari"])
        let paused = ContinuousClock.now
        update(isPlaying: false)
        #expect(!bars.isTicking)
        await until(every: .milliseconds(5)) { ear.closes == 1 }
        #expect(ear.closes == 1 && !listener.isListening)
        #expect(paused.duration(to: .now) < .milliseconds(500) || ProcessInfo.processInfo.environment["CI"] != nil)
        // Behind the lock screen nobody sees them, so nobody listens either.
        update(isPlaying: true)
        window.isSeen = false
        #expect(!bars.isTicking)
        await until(every: .milliseconds(5)) { ear.closes == 2 }
        #expect(!listener.isListening)
    }

    /// Bars with no room for their gaps have no width, rather than a negative one that is painted
    /// outside the view.
    @Test(arguments: [0, 3, 6] as [CGFloat])
    func aViewNarrowerThanItsGapsPaintsNothing(_ width: CGFloat) throws {
        let view = VisualizerView(frame: NSRect(x: 0, y: 0, width: width, height: 14))
        view.update(isPlaying: false, color: .white, mode: .still, tintEase: nil)
        view.layoutSubtreeIfNeeded()
        let layer = try #require(view.layer)
        let side = 40
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.translateBy(x: 10, y: 10)
        layer.render(in: context)
        let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: side * side)
        #expect(!UnsafeBufferPointer(start: pixels, count: side * side).contains { $0 > 0 })
    }

    private func find(in view: NSView) -> VisualizerView? {
        if let bars = view as? VisualizerView { return bars }
        return view.subviews.lazy.compactMap { find(in: $0) }.first
    }
}

/// Off the screen, yet seen or covered as the test says.
@MainActor
private final class SeenWindow: NSWindow {
    var isSeen = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
}
