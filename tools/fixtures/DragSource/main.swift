import AppKit

/// A window with one file you can drag. On launch it writes the handle's centre, in global
/// top-left coordinates, to the path given with --report, so a script can aim a real drag at it.
final class HandleView: NSView, NSDraggingSource {
    let file: URL

    init(file: URL) {
        self.file = file
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.2, green: 0.24, blue: 0.4, alpha: 1).cgColor
        layer?.cornerRadius = 14
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let icon = NSWorkspace.shared.icon(forFile: file.path)
        icon.draw(in: NSRect(x: bounds.midX - 32, y: bounds.midY - 20, width: 64, height: 64))
        let label = file.lastPathComponent as NSString
        label.draw(at: NSPoint(x: 12, y: 10), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12)])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(NSRect(x: bounds.midX - 32, y: bounds.midY - 32, width: 64, height: 64),
                              contents: NSWorkspace.shared.icon(forFile: file.path))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

final class Fixture: NSObject, NSApplicationDelegate {
    var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let file = URL(fileURLWithPath: value("--file") ?? "/tmp/lilt-shelf-sample.txt")
        if !FileManager.default.fileExists(atPath: file.path) { try? "Dropped on Lilt.\n".write(to: file, atomically: true, encoding: .utf8) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 180), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Drag me to the notch"
        let handle = HandleView(file: file)
        window.contentView = handle
        let screen = NSScreen.screens.first!.frame
        window.setFrameTopLeftPoint(NSPoint(x: 260, y: screen.maxY - 300))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            let rect = handle.convert(handle.bounds, to: nil)
            let onScreen = self.window.convertToScreen(rect)
            let center = ["x": onScreen.midX, "y": screen.maxY - onScreen.midY]
            if let report = value("--report"), let data = try? JSONSerialization.data(withJSONObject: center) {
                try? data.write(to: URL(fileURLWithPath: report))
            }
        }
    }
}

let app = NSApplication.shared
let delegate = Fixture()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
