import CoreGraphics
import Testing
@testable import LiltCore

@Suite("Island placement")
struct IslandPlacementTests {
    /// A 13-inch MacBook Air's display as macOS reports it, with its origin at `x`: the notch is
    /// 179 pt wide, centred. `ownSpace` reports the areas beside it from the display's own corner.
    private func laptop(at x: CGFloat = 0, ownSpace: Bool = false) -> DisplayFacts {
        let from = ownSpace ? 0 : x
        return DisplayFacts(id: 1, frame: CGRect(x: x, y: 0, width: 1470, height: 956),
                            visibleFrame: CGRect(x: x, y: 65, width: 1470, height: 858), safeAreaTop: 32,
                            topLeftArea: CGRect(x: from, y: 924, width: 645.5, height: 32),
                            topRightArea: CGRect(x: from + 824.5, y: 924, width: 645.5, height: 32))
    }

    private func external(_ id: UInt32 = 2, at x: CGFloat = 0) -> DisplayFacts {
        DisplayFacts(id: id, frame: CGRect(x: x, y: 0, width: 2560, height: 1440),
                     visibleFrame: CGRect(x: x, y: 0, width: 2560, height: 1410))
    }

    @Test(arguments: [0, 2560, -1470, -700] as [CGFloat], [false, true])
    func theIslandCentresOnTheNotchWhereverTheDisplayIs(x: CGFloat, ownSpace: Bool) throws {
        let placement = try #require(IslandPlacement.on([external(at: x > 0 ? 0 : x + 1470), laptop(at: x, ownSpace: ownSpace)]))
        #expect(placement.screenID == 1)
        #expect(placement.notch == NotchMetrics(width: 179, height: 32, hasNotch: true))
        #expect(placement.notchCenterX == x + 735)
    }

    /// Without a strip beside the housing there is no notch to hang from, whatever the areas say.
    @Test func areasWithoutANotchGetTheSimulatedOne() throws {
        var flat = laptop()
        flat.safeAreaTop = 0
        var closed = laptop()
        closed.topLeftArea = CGRect(x: 0, y: 924, width: 735, height: 32)
        closed.topRightArea = CGRect(x: 735, y: 924, width: 735, height: 32)
        for display in [flat, closed] {
            let placement = try #require(IslandPlacement.on([display]))
            #expect(placement.notch == .simulated(menuBarHeight: 33))
            #expect(placement.notchCenterX == 735)
        }
    }

    /// Without a notch the island goes to the main display, the one with the menu bar, which
    /// macOS lists first, and not to the one that happens to have the active window.
    @Test func withoutANotchTheIslandGoesToTheMainDisplay() throws {
        let placement = try #require(IslandPlacement.on([external(2), external(3, at: 2560)]))
        #expect(placement.screenID == 2)
        #expect(placement.notchCenterX == 1280)
        #expect(placement.notch == .simulated(menuBarHeight: 30))
    }

    @Test func withoutADisplayThereIsNoPlacement() {
        #expect(IslandPlacement.on([]) == nil)
    }
}
