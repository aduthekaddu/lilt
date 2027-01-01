import Testing
@testable import Lilt

@Suite("Visualizer ticker")
struct VisualizerTickerTests {
    @Test func theLinkRunsOnlyWhilePlayingTickedBarsAreOnScreen() {
        #expect(VisualizerTicker.wantsLink(isPlaying: true, mode: .ticked, inWindow: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: false, mode: .ticked, inWindow: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .still, inWindow: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .smooth, inWindow: true))
        #expect(!VisualizerTicker.wantsLink(isPlaying: true, mode: .ticked, inWindow: false))
    }
}
