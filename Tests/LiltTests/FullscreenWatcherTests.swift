import AppKit
import Testing
@testable import Lilt

@MainActor
@Suite("Fullscreen watcher")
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
}
