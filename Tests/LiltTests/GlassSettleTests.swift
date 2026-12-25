import Foundation
import Testing
@testable import Lilt
import LiltCore

/// A close keeps the glass until the shape settles. A play or pause during that close used to
/// bump the revision the settle was waiting on, and the glass stayed mounted.
@MainActor
@Suite("Glass comes down after a close")
struct GlassSettleTests {
    private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

    private func track(playing: Bool) -> Activity {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        return Activity(
            id: "nowplaying", source: "nowplaying", priority: playing ? .active : .ambient,
            content: .nowPlaying(NowPlayingContent(
                title: "Spring Constant", artist: "The Dampers", isPlaying: playing,
                duration: 214, elapsed: playing ? 10 : 15, elapsedAnchor: when)),
            startedAt: when)
    }

    @Test(.enabled(if: SurfaceStyle.glassAvailable, "Liquid Glass needs macOS 26"))
    func aContentUpdateDuringCloseUnmountsTheGlass() async {
        let controller = IslandController(notch: notch, behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        defer { if controller.model.isExpanded { controller.send(.command(.collapse)) } }
        controller.updateReduceTransparency(false)
        controller.updateAppearance(surface: .glass, accent: nil)
        controller.send(.upsert(track(playing: true), alert: false))
        controller.send(.command(.expand))
        #expect(controller.state.glassMounted)
        #expect(controller.state.presentation.kind == .expanded)

        controller.send(.command(.collapse))
        #expect(controller.state.presentation.kind == .compact)
        #expect(controller.state.glassMounted)
        let duringClose = controller.state.contentSize
        let geometry = controller.state.geometry
        #expect(duringClose.width > geometry.width)
        let settles = controller.pendingWork
        #expect(settles > 0)
        let revision = controller.state.revision

        controller.send(.upsert(track(playing: false), alert: false))
        #expect(controller.state.glassMounted)
        #expect(controller.state.geometry == geometry)
        #expect(controller.state.contentSize == duringClose)
        #expect(controller.pendingWork == settles)
        #expect(controller.state.revision > revision)

        // Other suites can hold the main thread for a second or more, so the limit is generous.
        // The loop ends as soon as the glass is gone.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, controller.state.glassMounted || controller.pendingWork > 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!controller.state.glassMounted)
        #expect(controller.pendingWork == 0)
        // `contentSize` is `CGFloat` and geometry is `Double`. Comparing the two types
        // inside `#expect` reports equal numbers as unequal.
        let settled = CGSize(width: geometry.width, height: geometry.height)
        #expect(controller.state.contentSize == settled)
    }
}
