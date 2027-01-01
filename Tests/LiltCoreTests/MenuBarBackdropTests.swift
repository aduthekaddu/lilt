import CoreGraphics
import Testing
@testable import LiltCore

@Suite("Menu bar backdrop")
struct MenuBarBackdropTests {
    private static let notchedMacBook = DisplayFacts(
        id: 1,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
        safeAreaTop: 37,
        topLeftArea: CGRect(x: 0, y: 945, width: 660, height: 37),
        topRightArea: CGRect(x: 852, y: 945, width: 660, height: 37)
    )

    private static let studioDisplay = DisplayFacts(
        id: 2,
        frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
        safeAreaTop: 0
    )

    @Test func disabledOrAsleepProducesNoBackdrops() {
        #expect(MenuBarBackdropPlan.layouts(for: [Self.notchedMacBook], style: .off, roundedCorners: true).isEmpty)
        #expect(MenuBarBackdropPlan.layouts(for: [Self.notchedMacBook], style: .black, roundedCorners: true, isAsleep: true).isEmpty)
        #expect(MenuBarBackdropPlan.layouts(for: [], style: .black, roundedCorners: true).isEmpty)
    }

    @Test func notchedDisplayUsesSafeAreaTopAndRoundedCorners() {
        let rounded = MenuBarBackdropPlan.layouts(for: [Self.notchedMacBook], style: .black, roundedCorners: true)
        #expect(rounded.count == 1)
        let layout = rounded[0]
        #expect(layout.screenID == 1)
        #expect(layout.barHeight == 37)
        #expect(layout.cornerRadius == MenuBarBackdropLayout.defaultCornerRadius)
        #expect(layout.frame == CGRect(x: 0, y: 982 - (37 + 12), width: 1512, height: 49))

        let square = MenuBarBackdropPlan.layouts(for: [Self.notchedMacBook], style: .black, roundedCorners: false)
        #expect(square.count == 1)
        #expect(square[0].cornerRadius == 0)
        #expect(square[0].frame == CGRect(x: 0, y: 982 - 37, width: 1512, height: 37))
    }

    @Test func multiDisplayTargetsNotchedDisplayWhenPresentAndMainOtherwise() {
        let mixed = MenuBarBackdropPlan.layouts(for: [Self.studioDisplay, Self.notchedMacBook], style: .black, roundedCorners: true)
        #expect(mixed.map(\.screenID) == [Self.notchedMacBook.id])

        let desktopOnly = MenuBarBackdropPlan.layouts(for: [Self.studioDisplay], style: .tinted, roundedCorners: true)
        #expect(desktopOnly.count == 1)
        #expect(desktopOnly[0].screenID == Self.studioDisplay.id)
        #expect(desktopOnly[0].barHeight == 25)
    }

    @Test func fullscreenHidesOnlyTheFullscreenDisplay() {
        let hidden = MenuBarBackdropPlan.layouts(
            for: [Self.notchedMacBook],
            style: .black,
            roundedCorners: true,
            fullscreenDisplayIDs: [Self.notchedMacBook.id]
        )
        #expect(hidden.isEmpty)

        let otherFullscreen = MenuBarBackdropPlan.layouts(
            for: [Self.notchedMacBook, Self.studioDisplay],
            style: .black,
            roundedCorners: true,
            fullscreenDisplayIDs: [Self.studioDisplay.id]
        )
        #expect(otherFullscreen.map(\.screenID) == [Self.notchedMacBook.id])
    }

    @Test func tintedFillKeepsBackdropDarkToHideNotch() {
        let black = MenuBarBackdropPlan.fillColor(style: .black, accent: ActivityColor(red: 1, green: 0.4, blue: 0.2))
        #expect(black == ActivityColor(red: 0, green: 0, blue: 0))

        let tinted = MenuBarBackdropPlan.fillColor(style: .tinted, accent: ActivityColor(red: 1, green: 0.5, blue: 0.2))
        #expect(tinted.red > 0.1 && tinted.red < 0.2)
        #expect(tinted.green > 0.05 && tinted.green < 0.1)
        #expect(tinted.blue > 0.02 && tinted.blue < 0.05)

        let noAccent = MenuBarBackdropPlan.fillColor(style: .tinted, accent: nil)
        #expect(noAccent == ActivityColor(red: 0, green: 0, blue: 0))
    }
}
