import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// The tests that click, one at a time: SwiftUI drops a press when a press in another window of
/// the process comes between its down and its up.
@Suite("Pointer", .serialized)
enum PointerTests {}

/// One of Lilt's views in the island's panel, with a pointer that exists only in this process.
/// SwiftUI takes clicks only in a window that is on screen, so the panel is ordered in, but far
/// off every display, fully transparent and never key. Points are the view's own, from its top left.
@MainActor
final class OffscreenPointer {
    let panel: IslandPanel
    private let hosting: NSView
    private let size: CGSize
    private var isInside = false

    /// SwiftUI ignores hover while macOS hides the cursor, which it does from a key press until the
    /// mouse moves. That is the person at this Mac typing. This pointer is always there. SwiftUI asks
    /// AppKit itself, so there is nothing of Lilt's to stand in for; the answer is set once for the whole run.
    private static let isNeverHidden: Void = {
        guard let isHidden = class_getClassMethod(NSCursor.self, Selector(("_isHidden"))) else { return }
        let never: @convention(block) (AnyObject) -> Bool = { _ in false }
        method_setImplementation(isHidden, imp_implementationWithBlock(never))
    }()

    convenience init<Content: View>(_ view: Content, size: CGSize) {
        let hosting = FirstMouseHostingView(rootView: view)
        self.init(hosting, hosting: hosting, size: size)
    }

    /// `hosting` is the SwiftUI view inside `content`, which gets the pointer's moves from AppKit.
    init(_ content: NSView, hosting: NSView, size: CGSize) {
        _ = NSApplication.shared
        _ = Self.isNeverHidden
        self.size = size
        self.hosting = hosting
        panel = IslandPanel(frame: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size))
        panel.contentView = content
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        content.layoutSubtreeIfNeeded()
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// Lets SwiftUI take in what just happened.
    func settle(_ seconds: TimeInterval = 0.01) async {
        try? await Task.sleep(for: .seconds(seconds))
        hosting.layoutSubtreeIfNeeded()
    }

    func move(to point: CGPoint) async {
        if !isInside, let area = hosting.trackingAreas.first(where: { $0.owner === hosting && $0.options.contains(.mouseMoved) }),
           let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: location(point), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                context: nil, eventNumber: 0, trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil) {
            isInside = true
            hosting.mouseEntered(with: entered)
        }
        if let moved = event(.mouseMoved, at: point) { hosting.mouseMoved(with: moved) }
        await settle()
    }

    func click(_ point: CGPoint, modifiers: NSEvent.ModifierFlags = []) async {
        await press(point, modifiers: modifiers)
        await release(point)
    }

    /// A click into text that is edited. On macOS 26 AppKit's text view waits inside the press until the button
    /// comes up, so the release comes from a timer that fires only during that wait. Posting it any other time
    /// stops the main run loop, which ends the test run as if all of it had passed.
    func clickText(_ point: CGPoint) async {
        await move(to: point)
        guard let down = event(.leftMouseDown, at: point) else { return }
        nonisolated(unsafe) let up = event(.leftMouseUp, at: point)
        let whileWaiting = Timer(timeInterval: 0.01, repeats: false) { _ in
            if let up { NSApp.postEvent(up, atStart: false) }
        }
        RunLoop.main.add(whileWaiting, forMode: .eventTracking)
        panel.sendEvent(down)
        whileWaiting.invalidate()
        await settle()
        await release(point)
    }

    func press(_ point: CGPoint, modifiers: NSEvent.ModifierFlags = []) async {
        await move(to: point)
        if let down = event(.leftMouseDown, at: point, modifiers: modifiers) { panel.sendEvent(down) }
        await settle()
    }

    /// Moves with the button held.
    func drag(to point: CGPoint) async {
        if let dragged = event(.leftMouseDragged, at: point) { panel.sendEvent(dragged) }
        await settle()
    }

    func release(_ point: CGPoint) async {
        if let up = event(.leftMouseUp, at: point) { panel.sendEvent(up) }
        await settle()
    }

    /// What VoiceOver finds in the view.
    func spoken() async -> [SpokenElement] { await SpokenElement.all(in: hosting) }

    /// Where the element is in the view.
    func area(of element: SpokenElement) -> CGRect {
        let frame = panel.convertFromScreen(element.frame)
        return CGRect(x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The pixels of `area` whose red is above `least`.
    struct Ink: Equatable {
        /// Where they are, to half a point; null when there are none.
        var box = CGRect.null
        /// How bright they are together.
        var light = 0
    }

    func ink(in area: CGRect, above least: UInt8 = 12) -> Ink {
        // Drawing takes main thread time from the tests that run beside this one: 84 ms for a strip as wide
        // as the page with 4 pixels a point, 11 ms with 2.
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(area.width * scale), pixelsHigh: Int(area.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return Ink() }
        rep.size = area.size
        hosting.cacheDisplay(in: area, to: rep)
        guard let bytes = rep.bitmapData else { return Ink() }
        var (left, right, top, bottom, light) = (Int.max, -1, Int.max, -1, 0)
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let level = bytes[y * rep.bytesPerRow + x * 4]
                guard level > least else { continue }
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), y)
                light += Int(level)
            }
        }
        guard right >= 0 else { return Ink() }
        return Ink(box: CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale, width: CGFloat(right - left + 1) / scale,
                               height: CGFloat(bottom - top + 1) / scale), light: light)
    }

    /// The ink once the drawing rests.
    func rest(of area: CGRect, above least: UInt8 = 12, after start: Ink? = nil) async -> Ink {
        await frames(of: area, above: least, after: start).last!
    }

    /// The ink of every frame looked at until the drawing rests, at something other than `start`. Counted
    /// in looks, so a test that holds the main thread does not end it early.
    func frames(of area: CGRect, above least: UInt8 = 12, after start: Ink?) async -> [Ink] {
        var frames: [Ink] = []
        var still = 0
        while frames.count < 400, still < 10 {
            let frame = ink(in: area, above: least)
            still = frame != start && frame == frames.last ? still + 1 : 0
            frames.append(frame)
            try? await Task.sleep(for: .milliseconds(8))
        }
        return frames
    }

    /// The menu a right-click at `point` opens, without putting it on screen.
    func contextMenu(at point: CGPoint) -> NSMenu? {
        event(.rightMouseDown, at: point).flatMap(hosting.menu(for:))
    }

    func press(_ characters: String, code: UInt16, command: Bool = false) {
        guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        else { return }
        // The order `NSApplication` tries them in.
        if command, panel.performKeyEquivalent(with: down) { return }
        panel.sendEvent(down)
    }

    func type(_ text: String) async {
        for character in text { press(String(character), code: 0) }
        await settle()
    }

    /// What is drawn now.
    var picture: Data? {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    private func location(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: size.height - point.y) }

    private func event(_ type: NSEvent.EventType, at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: location(point), modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
}

/// The real island with the real shelf and timers behind it, preferences in memory, and an
/// `OffscreenPointer` to use it with. It opens as `lilt open` does, which takes no keyboard.
@MainActor
final class PointedIsland {
    let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                      behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    let shelf: ShelfSource
    let timers: TimerSource
    let actions = IslandActions()
    let pointer: OffscreenPointer
    private let host: IslandHostView
    private let size: CGSize

    init() {
        // A click anywhere else on the Mac would close the island.
        controller.watchClicks = { _ in nil }
        let defaults = MemoryDefaults()
        let shelf = ShelfSource(defaults: defaults)
        let timers = TimerSource(defaults: defaults)
        actions.clearShelf = { shelf.clear() }
        actions.removeShelfItems = { shelf.remove($0) }
        actions.undoShelf = { shelf.undo() }
        actions.toggleTimer = { timers.toggle($0) }
        actions.endActivity = { timers.cancel($0) }
        actions.undoTimer = { timers.undo() }
        actions.renameTimer = { timers.rename($0, to: $1) }
        timers.playsSound = false
        self.shelf = shelf
        self.timers = timers
        size = controller.canvasSize
        host = IslandHostView(controller: controller, actions: actions, artwork: ArtworkProvider())
        pointer = OffscreenPointer(host, hosting: host.focusTarget, size: size)
        pointer.panel.keyContent = host.focusTarget
        pointer.panel.isTyping = { [controller] in controller.model.isEditing }
        controller.onEditingEnded = { [weak panel = pointer.panel] in panel?.endTyping() }
        let activities = ActivityHost(controller: controller)
        shelf.start(activities)
        timers.start(activities)
    }

    func close() {
        shelf.stop()
        timers.stop()
        controller.send(.command(.collapse))
        pointer.close()
    }

    /// Opens the island and waits until its page is laid out.
    func open() async {
        controller.send(.command(.expand))
        await pointer.settle(0.1)
    }

    /// Opens the island with a pointer that rests on the notch and stays there. The host has to find it there:
    /// it looks whenever AppKit asks for tracking areas, which macOS 26 does again after the island has opened,
    /// and closes the island when the pointer is somewhere else.
    func hover() {
        let notch = pointer.panel.convertPoint(toScreen: host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.maxY - 1), to: nil))
        host.mouseLocation = { notch }
        host.updateTrackingAreas()
        controller.send(.pointerRested)
    }

    /// As the shared `until`, with the page laid out before each new look.
    func until(_ condition: () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            await pointer.settle(0.02)
        }
    }

    /// A point on the open page, from the top right corner of the room its body has.
    func body(fromRight x: CGFloat, fromTop y: CGFloat) -> CGPoint {
        let geometry = controller.layout.geometry(for: controller.model.presentation)
        return CGPoint(x: size.width / 2 + geometry.width / 2 - IslandLayout.pageInset - x,
                       y: controller.layout.notch.height + IslandLayout.pageTop + y)
    }
}
