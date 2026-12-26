import AppKit
import Testing
@testable import Lilt

@Suite("Menu bar item")
@MainActor
struct MenuBarItemTests {
    @Test func theMenuOffersTheWelcomeAndAbout() throws {
        let delegate = AppDelegate()
        let menu = MenuBarItem.menu(target: delegate)
        #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            == ["Open Island", "Settings…", "Hide Island", "Welcome to Lilt", "About Lilt", "Quit Lilt"])
        for title in ["Welcome to Lilt", "About Lilt"] {
            let item = try #require(menu.item(withTitle: title))
            #expect(item.target === delegate)
            #expect(delegate.responds(to: item.action))
        }
    }

    /// Only the shape counts in a template: the island is solid, and the display around it is empty.
    @Test func theIconIsATemplateOfAnIslandHangingFromADisplay() throws {
        let icon = MenuBarItem.icon()
        #expect(icon.isTemplate)
        #expect(icon.accessibilityDescription == "Lilt")
        let pixels = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        pixels.size = icon.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
        icon.draw(in: NSRect(origin: .zero, size: icon.size))
        NSGraphicsContext.restoreGraphicsState()
        func ink(_ x: Int, _ y: Int) -> CGFloat { pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        #expect(ink(18, 12) > 0.9)
        #expect(ink(8, 12) < 0.1)
        #expect(ink(28, 12) < 0.1)
        #expect(ink(18, 22) < 0.1)
    }
}
