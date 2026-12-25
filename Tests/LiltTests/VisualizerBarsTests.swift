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
            let shown = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 60, height: 40),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
            shown.isReleasedWhenClosed = false
            shown.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            bars = try #require(find(in: hosting))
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
        let deadline = Date().addingTimeInterval(5)
        while bars != nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(bars == nil)
        window?.close()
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
