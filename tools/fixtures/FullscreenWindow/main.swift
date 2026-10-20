import AppKit

/// Opens a window, takes it fullscreen for `--seconds` (default 4), leaves fullscreen and quits.
/// Used to check that the island steps aside for fullscreen apps.
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let seconds: TimeInterval = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--seconds"), i + 1 < args.count, let s = Double(args[i + 1]) { return s }
        return 4
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 640, height: 400),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Lilt fullscreen fixture"
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = NSColor(srgbRed: 0.1, green: 0.12, blue: 0.2, alpha: 1)
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.window.toggleFullScreen(nil) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        print("entered fullscreen"); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.window.toggleFullScreen(nil) }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        print("exited fullscreen"); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = Fixture()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
