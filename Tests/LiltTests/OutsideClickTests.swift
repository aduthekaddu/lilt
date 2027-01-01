import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Clicks outside the island")
struct OutsideClickTests {
    /// Each click anywhere on the Mac wakes a process that watches for them.
    @Test func theyAreWatchedOnlyWhileTheIslandIsOpenAndOneClosesIt() {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        var click: (() -> Void)?
        controller.watchClicks = { onClick in
            click = onClick
            return { click = nil }
        }
        controller.send(.pointerEntered)
        #expect(click == nil)
        controller.send(.command(.expand))
        #expect(click != nil)
        click?()
        #expect(!controller.model.isExpanded)
        #expect(click == nil)
    }
}
