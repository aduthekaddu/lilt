import CoreGraphics
import Testing
@testable import LiltCore

@Suite("Fullscreen")
struct FullscreenTests {
    private let notched = CGRect(x: 0, y: 0, width: 1470, height: 956)
    private let video = WindowFacts(owner: 1, layer: 0, frame: CGRect(x: 0, y: 32, width: 1470, height: 924))
    /// Of an app at work on a second display, right of the first.
    private let editor = WindowFacts(owner: 2, layer: 0, frame: CGRect(x: 1500, y: 40, width: 1200, height: 900))

    private func isFullscreen(_ frontmost: Int32?, _ windows: WindowFacts...) -> Bool {
        Fullscreen.isOn(notched, safeTop: 32, frontmost: frontmost, windows: windows)
    }

    private func menuBar(of display: CGRect) -> WindowFacts {
        WindowFacts(owner: 99, layer: 24, frame: CGRect(x: display.minX, y: display.minY, width: display.width, height: 33))
    }

    @Test func theAppInFrontIsFullscreen() {
        #expect(isFullscreen(1, video))
        // The other display is not this one.
        #expect(!Fullscreen.isOn(CGRect(x: 1470, y: 0, width: 1920, height: 1080), safeTop: 0, frontmost: 1, windows: [video, editor]))
        #expect(!isFullscreen(2, editor, WindowFacts(owner: 1, layer: 0, frame: CGRect(x: 0, y: 33, width: 1470, height: 858))))
    }

    @Test func itStaysFullscreenWhileAnotherAppHasTheKeyboard() {
        // At work on the second display, which has its own menu bar.
        #expect(isFullscreen(2, menuBar(of: CGRect(x: 1470, y: 0, width: 1920, height: 1080)), editor, video))
        // A launcher or a password manager over the video: a panel above all windows, or none yet.
        #expect(isFullscreen(3, WindowFacts(owner: 3, layer: 8, frame: CGRect(x: 400, y: 200, width: 600, height: 400)), video))
        #expect(isFullscreen(nil, video))
    }

    /// With a hidden Dock an ordinary window can be as large. The menu bar over it tells them apart.
    @Test func aLargeWindowOfAnAppBehindIsNotFullscreen() {
        let large = WindowFacts(owner: 1, layer: 0, frame: CGRect(x: 0, y: 33, width: 1470, height: 923))
        #expect(!isFullscreen(2, menuBar(of: notched), editor, large))
        let small = WindowFacts(owner: 2, layer: 0, frame: CGRect(x: 300, y: 100, width: 700, height: 500))
        #expect(!isFullscreen(2, small, large))
    }
}
