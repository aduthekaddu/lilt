import AppKit
import CoreGraphics
import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Menu bar backdrop window")
struct MenuBarBackdropWindowTests {
    private static let notched = DisplayFacts(
        id: 101,
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
        safeAreaTop: 37,
        topLeftArea: CGRect(x: 0, y: 945, width: 660, height: 37),
        topRightArea: CGRect(x: 852, y: 945, width: 660, height: 37)
    )

    private static let external = DisplayFacts(
        id: 202,
        frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
        safeAreaTop: 0
    )

    @Test func panelSitsBelowMenuBarAndIslandAndPassesClicksThrough() {
        _ = NSApplication.shared
        let panel = MenuBarBackdropPanel(frame: NSRect(x: -30000, y: -30000, width: 1512, height: 49))
        defer { panel.close() }
        let island = IslandPanel(frame: NSRect(x: -30000, y: -30000, width: 400, height: 100))
        defer { island.close() }

        #expect(panel.ignoresMouseEvents)
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!panel.hasShadow)
        #expect(panel.level.rawValue < Int(CGWindowLevelForKey(.mainMenuWindow)))
        #expect(panel.level.rawValue < Int(CGWindowLevelForKey(.statusWindow)))
        #expect(panel.level.rawValue < island.level.rawValue)
        #expect(panel.level.rawValue > Int(CGWindowLevelForKey(.normalWindow)))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func pathCoversStripAndRoundedCornersWithoutCoveringViewportCenter() {
        let path = MenuBarBackdropPath.cgPath(width: 1512, barHeight: 37, cornerRadius: 12)
        // Solid across the menu bar strip.
        #expect(path.contains(CGPoint(x: 20, y: 18)))
        #expect(path.contains(CGPoint(x: 756, y: 18)))
        #expect(path.contains(CGPoint(x: 1490, y: 18)))
        // Outer top-left and top-right rounded bezel corner ears are filled.
        #expect(path.contains(CGPoint(x: 1, y: 40)))
        #expect(path.contains(CGPoint(x: 1511, y: 40)))
        // Viewport directly below the menu bar in the interior stays completely clear.
        #expect(!path.contains(CGPoint(x: 11, y: 48)))
        #expect(!path.contains(CGPoint(x: 756, y: 42)))
        #expect(!path.contains(CGPoint(x: 1501, y: 48)))

        let square = MenuBarBackdropPath.cgPath(width: 1512, barHeight: 37, cornerRadius: 0)
        #expect(square.boundingBox == CGRect(x: 0, y: 0, width: 1512, height: 37))
    }

    @Test func controllerRemovesWindowsImmediatelyOnFullscreenOffAndSleep() {
        _ = NSApplication.shared
        var currentDisplays = [Self.notched]
        var orderedCount = 0
        let controller = MenuBarBackdropController(
            displays: { currentDisplays },
            makePanel: { frame in MenuBarBackdropPanel(frame: frame) },
            orderFront: { _ in orderedCount += 1 }
        )
        defer { controller.hideAll() }

        // Strictly off by default.
        controller.sync()
        #expect(controller.panels.isEmpty)

        // Enabling creates one backdrop panel with rounded corners.
        controller.update(style: .black, roundedCorners: true, accent: nil, reduceMotion: true)
        #expect(controller.panels.count == 1)
        #expect(orderedCount == 1)
        let panel = controller.panels[Self.notched.id]
        #expect(panel?.frame == CGRect(x: 0, y: 982 - 49, width: 1512, height: 49))
        #expect(panel?.backdropView.currentLayout?.cornerRadius == MenuBarBackdropLayout.defaultCornerRadius)

        // Fullscreen removes the backdrop window immediately.
        controller.setFullscreen(true, on: Self.notched.id)
        #expect(controller.panels.isEmpty)

        // Exiting fullscreen restores it cleanly.
        controller.setFullscreen(false, on: Self.notched.id)
        #expect(controller.panels.count == 1)

        // Display topology change adapts immediately (lid closed -> external display becomes sole display).
        currentDisplays = [Self.external]
        controller.sync()
        #expect(controller.panels[Self.notched.id] == nil)
        #expect(controller.panels[Self.external.id]?.frame == CGRect(x: 1512, y: 1440 - 37, width: 2560, height: 37))

        // Sleep hides everything and wake brings it back.
        controller.setAsleep(true)
        #expect(controller.panels.isEmpty)
        controller.setAsleep(false)
        #expect(controller.panels.count == 1)

        // Turning off removes the backdrop window immediately.
        controller.update(style: .off, roundedCorners: true, accent: nil, reduceMotion: true)
        #expect(controller.panels.isEmpty)
    }

    @Test func backdropAccentUsesDefaultBlueInArtworkModeAndFixedColorWhenFixed() {
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        preferences.accentMode = AccentMode.artwork.rawValue
        #expect(preferences.menuBarBackdropAccent == ActivityColor(hex: Preferences.defaultAccentHex))

        preferences.accentMode = AccentMode.fixed.rawValue
        preferences.accentHex = "#FF8800"
        #expect(preferences.menuBarBackdropAccent == ActivityColor(hex: "#FF8800"))
    }
}
