import AppKit

/// Opens a window, takes it fullscreen for `--seconds` (default 4), leaves fullscreen and quits.
/// Used to check that the island steps aside for fullscreen apps. With `--release <file>` it
/// leaves fullscreen as soon as that file exists (still within `--seconds`). With `--report
/// <file>` it appends "entered", "deadline" (just before leaving fullscreen at the deadline),
/// "exited", "gave up" or "exit timed out" there; it gives up
/// when the window is not fullscreen 4 seconds after launch (for example while Mission
/// Control is open).
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var entered = false
    var exited = false
    var leaving = false
    let seconds: TimeInterval = Double(Fixture.argument("--seconds") ?? "") ?? 4
    let report = Fixture.argument("--report")
    let release = Fixture.argument("--release")

    static func argument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    func note(_ line: String) {
        print(line); fflush(stdout)
        guard let report, let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: report) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: report, contents: data)
        }
    }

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
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard !self.entered else { return }
            self.note("gave up")
            NSApp.terminate(nil)
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        entered = true
        note("entered")
        leave(after: Date().addingTimeInterval(seconds))
        // Quit even if leaving fullscreen never completes, so the fixture cannot linger.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 4) {
            guard !self.exited else { return }
            self.note("exit timed out")
            NSApp.terminate(nil)
        }
    }

    /// Leaves fullscreen once the release file exists, or at the deadline (noted as "deadline"
    /// first, so a driver can tell). Polling stops once leaving has begun.
    func leave(after deadline: Date) {
        guard !leaving, !exited else { return }
        let released = release.map({ FileManager.default.fileExists(atPath: $0) }) == true
        if released || Date() >= deadline {
            if !released { note("deadline") }
            leaveFullScreen()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.leave(after: deadline) }
    }

    /// Asks to leave fullscreen at most once, and never while the window is not fullscreen, so
    /// it cannot toggle fullscreen back on.
    func leaveFullScreen() {
        guard !leaving, window.styleMask.contains(.fullScreen) else { return }
        leaving = true
        window.toggleFullScreen(nil)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        exited = true
        note("exited")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = Fixture()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
