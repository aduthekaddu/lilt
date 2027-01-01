import Testing
@testable import Lilt

@Suite("Visualizer ticker")
struct VisualizerTickerTests {
    @Test func theLinkRunsOnlyWhilePlayingTickedBarsAreOnScreen() {
        #expect(VisualizerTicker.wantsLink(isPlaying: true, mode: .ticked, isSeen: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: false, mode: .ticked, isSeen: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .still, isSeen: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .smooth, isSeen: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .ticked, isSeen: false))
        #expect(VisualizerTicker.wantsLink(isPlaying: true, mode: .live, isSeen: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .live, isSeen: true, isQuiet: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: false, mode: .live, isSeen: true))
    }
}
