import AppKit
import LiltCore
import Testing
@testable import Lilt

@MainActor
/// One at a time: a notification that one test posts reaches the watcher of another.
@Suite("Fullscreen watcher", .serialized)
struct FullscreenWatcherTests {
    /// The lid closes, or a display is plugged in or out: the island is on another display, among other windows.
    @Test func itLooksAgainWhenTheDisplaysChange() async {
        var looks = 0
        let watcher = FullscreenWatcher {
            looks += 1
            return nil
        }
        watcher.start()
        let first = looks
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(await until(looks: 100) { looks > first })

        watcher.stop()
        let last = looks
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try? await Task.sleep(for: .seconds(0.6))
        #expect(looks == last)
    }

    /// Mission Control closes on a fullscreen app: its window grows from the thumbnail, past the first look.
    @Test func itLooksAgainWhenTheWindowHasItsFullSize() async throws {
        let screen = try #require(NSScreen.screens.first).frame
        let desktop = WindowFacts(owner: 2, layer: Int(CGWindowLevelForKey(.desktopIconWindow)), frame: CGRect(origin: .zero, size: screen.size))
        let video = WindowFacts(owner: 1, layer: 0, frame: CGRect(x: 0, y: 33, width: screen.width, height: screen.height - 33))
        var growing = video
        growing.frame = video.frame.insetBy(dx: 32, dy: 18)
        // The first is the look at the start, the second the one that comes too early.
        var looks = 0
        let watcher = FullscreenWatcher { option in
            if option == .optionAll { return [video, desktop] }
            looks += 1
            return [looks > 2 ? video : growing]
        } screenFrame: {
            (screen, 32)
        }
        watcher.start()
        defer { watcher.stop() }
        #expect(!watcher.isFullscreen)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(await until(looks: 150) { watcher.isFullscreen })
    }
}
