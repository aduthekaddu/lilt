import AppKit
import CoreGraphics
import Foundation

/// Synthesized HID input. Posting needs the Accessibility (post event) grant for the
/// responsible process; without it macOS silently drops the events.
enum Input {
    private static let source = CGEventSource(stateID: .hidSystemState)

    static var cursor: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    static func move(to point: CGPoint, dragging: Bool = false) {
        let type: CGEventType = dragging ? .leftMouseDragged : .mouseMoved
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Moves along a straight line with an ease-in-out profile, the way a hand approaches a target.
    static func glide(to target: CGPoint, duration: Double, dragging: Bool = false) {
        let start = cursor
        let steps = max(2, Int(duration * 120))
        let begin = Clock.now()
        for step in 1...steps {
            let p = Double(step) / Double(steps)
            let eased = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            let point = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
            Clock.sleep(until: begin + duration * p)
            move(to: point, dragging: dragging)
        }
    }

    /// Whether this process has posted a left-button down without its up.
    private(set) static var buttonHeld = false

    static func mouseDown(at point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        buttonHeld = true
    }

    static func mouseUp(at point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        buttonHeld = false
    }

    /// Ends a held drag without dropping: Escape makes the system cancel the drag session (the
    /// item snaps back to its source), then the button is released where the cursor is.
    static func cancelDrag() {
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
        usleep(200_000)
        mouseUp(at: cursor)
    }

    static func click(at point: CGPoint, right: Bool = false) {
        if right {
            CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right)?.post(tap: .cghidEventTap)
            usleep(40_000)
            CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right)?.post(tap: .cghidEventTap)
            return
        }
        mouseDown(at: point)
        usleep(40_000)
        mouseUp(at: point)
    }

    /// Continuous (trackpad-like) scroll with gesture phases, which is what swipe handlers listen for.
    static func swipe(dx: Int32, dy: Int32, steps: Int, duration: Double) {
        let begin = Clock.now()
        for step in 0...steps {
            let phase: Int64 = step == 0 ? 1 : (step == steps ? 4 : 2) // began, changed, ended
            let deltaX = step == steps ? 0 : dx / Int32(steps)
            let deltaY = step == steps ? 0 : dy / Int32(steps)
            if let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) {
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                event.post(tap: .cghidEventTap)
            }
            Clock.sleep(until: begin + duration * Double(step + 1) / Double(steps + 1))
        }
    }

    enum MediaKey: Int32 {
        case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
        case play = 16, next = 17, previous = 18, illuminationUp = 21, illuminationDown = 22
    }

    static func press(_ key: MediaKey) {
        for down in [true, false] {
            let flags: UInt = down ? 0xA00 : 0xB00
            let data1 = Int((key.rawValue << 16)) | Int(flags)
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }
}
