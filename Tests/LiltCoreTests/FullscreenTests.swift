import CoreGraphics
import Testing
@testable import LiltCore

/// The lists are what macOS 27.3 reported on a display of 1470 x 956 with a notch of 32 and a menu bar of 33.
@Suite("Fullscreen")
struct FullscreenTests {
    private static let notched = CGRect(x: 0, y: 0, width: 1470, height: 956)
    private static let finderDesktop = WindowFacts(owner: 90, layer: -2147483603, frame: notched)
    /// Right of the display with the notch, with a Space of its own.
    private static let second = CGRect(x: 1470, y: 0, width: 1920, height: 1080)

    private static let video: Int32 = 1, editor: Int32 = 2, launcher: Int32 = 3

    /// The app's window as large as it gets beside a hidden Dock.
    private static func maximised(_ app: Int32) -> [WindowFacts] {
        [WindowFacts(owner: 80, layer: 24, frame: CGRect(x: 0, y: 0, width: 1470, height: 33)),
         WindowFacts(owner: 81, layer: 20, frame: notched),
         WindowFacts(owner: app, layer: 0, frame: CGRect(x: 0, y: 33, width: 1470, height: 923)),
         WindowFacts(owner: 80, layer: -2147483602, frame: CGRect(x: 0, y: 0, width: 1470, height: 81)),
         finderDesktop,
         WindowFacts(owner: 82, layer: -2147483624, frame: notched),
         WindowFacts(owner: 83, layer: -2147483625, frame: notched),
         WindowFacts(owner: 80, layer: -2147483626, frame: notched)]
    }

    /// The app in native fullscreen, in a Space of its own.
    private static func fullscreen(_ app: Int32) -> [WindowFacts] {
        [WindowFacts(owner: 84, layer: 25, frame: CGRect(x: 0, y: 0, width: 1470, height: 33)),
         WindowFacts(owner: 80, layer: 24, frame: CGRect(x: 0, y: 0, width: 1470, height: 33)),
         WindowFacts(owner: app, layer: 0, frame: CGRect(x: 0, y: 33, width: 1470, height: 32)),
         WindowFacts(owner: app, layer: 0, frame: CGRect(x: 0, y: 33, width: 1470, height: 923)),
         WindowFacts(owner: 82, layer: -2147483622, frame: notched),
         WindowFacts(owner: 82, layer: -2147483624, frame: notched),
         WindowFacts(owner: 80, layer: -2147483626, frame: notched)]
    }

    /// At work on the second display, which has its own menu bar and desktop.
    private static let workOnSecond = [WindowFacts(owner: 80, layer: 24, frame: CGRect(x: 1470, y: 0, width: 1920, height: 30)),
                                       WindowFacts(owner: editor, layer: 0, frame: CGRect(x: 1500, y: 40, width: 1200, height: 900)),
                                       WindowFacts(owner: 90, layer: -2147483603, frame: second)]

    /// Finder keeps its desktop while a fullscreen Space hides it, unless its desktop is turned off.
    private func isFullscreen(on display: CGRect = notched, safeTop: Double = 32, _ frontmost: Int32?, _ onScreen: [WindowFacts],
                              desktopTurnedOff: Bool = false) -> Bool {
        let onScreen = desktopTurnedOff ? onScreen.filter { $0.layer != Self.finderDesktop.layer } : onScreen
        return Fullscreen.isOn(display, safeTop: safeTop, frontmost: frontmost, windows: onScreen,
                               everyWindow: desktopTurnedOff ? onScreen : onScreen + [Self.finderDesktop])
    }

    @Test func aMaximisedWindowIsNotFullscreen() {
        #expect(!isFullscreen(Self.video, Self.maximised(Self.video)))
        let note = WindowFacts(owner: Self.editor, layer: 0, frame: CGRect(x: 300, y: 100, width: 700, height: 500))
        #expect(!isFullscreen(Self.editor, [note] + Self.maximised(Self.video)))
        #expect(!isFullscreen(Self.editor, Self.workOnSecond + Self.maximised(Self.video)))
    }

    /// Without a notch the island is as high as the menu bar, so a maximised window starts exactly at its line.
    @Test func aMaximisedWindowIsNotFullscreenWithoutANotch() {
        let menuBar = WindowFacts(owner: 80, layer: 24, frame: CGRect(x: 1470, y: 0, width: 1920, height: 30))
        let window = WindowFacts(owner: Self.video, layer: 0, frame: CGRect(x: 1470, y: 30, width: 1920, height: 1050))
        let desktop = WindowFacts(owner: 90, layer: -2147483603, frame: Self.second)
        #expect(!isFullscreen(on: Self.second, safeTop: 30, Self.video, [menuBar, window, desktop]))
        let whole = WindowFacts(owner: Self.video, layer: 0, frame: Self.second)
        #expect(isFullscreen(on: Self.second, safeTop: 30, Self.video, [menuBar, whole]))
    }

    @Test func anAppInNativeFullscreenIs() {
        #expect(isFullscreen(Self.video, Self.fullscreen(Self.video)))
        #expect(!isFullscreen(on: Self.second, safeTop: 30, Self.video, Self.fullscreen(Self.video) + Self.workOnSecond))
    }

    @Test func itStaysFullscreenWhileAnotherAppHasTheKeyboard() {
        #expect(isFullscreen(Self.editor, Self.workOnSecond + Self.fullscreen(Self.video)))
        // A launcher or a password manager over the video, or no app at all for a moment.
        let panel = WindowFacts(owner: Self.launcher, layer: 8, frame: CGRect(x: 400, y: 200, width: 600, height: 400))
        #expect(isFullscreen(Self.launcher, [panel] + Self.fullscreen(Self.video)))
        #expect(isFullscreen(nil, Self.fullscreen(Self.video)))
    }

    /// A game or a player that covers the display by itself, beside the notch or right below it, stays in the Space with the desktop.
    @Test(arguments: [0.0, 32]) func aWindowOverTheMenuBarIsFullscreen(top: Double) {
        let window = WindowFacts(owner: Self.video, layer: 0, frame: CGRect(x: 0, y: top, width: 1470, height: 956 - top))
        #expect(isFullscreen(Self.video, [window] + Self.maximised(Self.editor)))
    }

    /// Then the two lists look the same. The app in front counts, as it did in Lilt 1.0.0, and one behind never does.
    @Test func withoutAnyDesktopOnlyTheAppInFrontCounts() {
        #expect(isFullscreen(Self.video, Self.fullscreen(Self.video), desktopTurnedOff: true))
        #expect(isFullscreen(Self.video, Self.maximised(Self.video), desktopTurnedOff: true))
        let note = WindowFacts(owner: Self.editor, layer: 0, frame: CGRect(x: 300, y: 100, width: 700, height: 500))
        #expect(!isFullscreen(Self.editor, [note] + Self.maximised(Self.video), desktopTurnedOff: true))
    }
}
