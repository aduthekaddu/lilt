import AppKit
import CoreGraphics
import Foundation

/// Synthesized HID input. Posting needs the Accessibility (post event) grant for the
/// responsible process; without it macOS silently drops the events.
///
/// Every event goes through one lock, so `halt()` (run from a signal handler while a scenario
/// may still be posting) never interleaves with a scenario's events and stops them for good.
enum Input {
    private static let source = CGEventSource(stateID: .hidSystemState)
    private static let lock = NSRecursiveLock()
    private static var halted = false
    enum Button: Equatable {
        case left, right
    }

    /// The button this process has pressed and not yet released, and whether that press is a drag.
    private static var held: Button?
    private static var heldForDrag = false

    /// Posts `event` and then records its effect, unless input has been halted. Returns whether
    /// it was posted: an event that could not be created changes no state. `force` is for the
    /// releases `halt()` makes after input has stopped.
    @discardableResult
    private static func post(_ event: CGEvent?, force: Bool = false, _ effect: () -> Void = {}) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !halted || force, let event else { return false }
        event.post(tap: .cghidEventTap)
        effect()
        return true
    }

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static var cursor: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    static func move(to point: CGPoint, dragging: Bool = false) {
        let type: CGEventType = dragging ? .leftMouseDragged : .mouseMoved
        post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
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
    static var buttonHeld: Bool { locked { held == .left } }
    /// Whether the held button belongs to a drag, so releasing it would drop something.
    static var dragHeld: Bool { locked { held == .left && heldForDrag } }

    static func mouseDown(at point: CGPoint, drag: Bool = false) {
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)) {
            held = .left
            heldForDrag = drag
        }
    }

    static func mouseUp(at point: CGPoint) {
        release(.left, at: point)
    }

    /// Posts the up for `button` and, only once it was posted, forgets that the button is held.
    /// If the event cannot be created the button stays held, so `halt()` tries again.
    @discardableResult
    private static func release(_ button: Button, at point: CGPoint, force: Bool = false) -> Bool {
        let type: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp
        let mouseButton: CGMouseButton = button == .left ? .left : .right
        return post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton), force: force) {
            if held == button {
                held = nil
                heldForDrag = false
            }
        }
    }

    /// Ends a held drag without dropping: Escape makes the system cancel the drag session (the
    /// item snaps back to its source), then the button is released where the cursor is.
    @discardableResult
    private static func cancelDrag(force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        for down in [true, false] {
            post(CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down), force: force)
            usleep(30_000)
        }
        usleep(200_000)
        return release(.left, at: cursor, force: force)
    }

    enum Release: Equatable {
        case nothing, released, cancelledDrag
        /// The release could not be posted; the button may still be down.
        case stillHeld
    }

    /// Lets go of whichever button is held (a drag is cancelled, a plain press released) and
    /// then drops every later event. Used at the end of every scenario and when the probe is
    /// interrupted. A release that cannot be posted is retried a few times, and again by any
    /// later call, since the button stays recorded as held.
    @discardableResult
    static func halt() -> Release {
        lock.lock()
        defer { lock.unlock() }
        halted = true
        guard let button = held else { return .nothing }
        let drag = button == .left && heldForDrag
        for attempt in 0..<3 {
            if attempt > 0 { usleep(50_000) }
            let ok = drag ? cancelDrag(force: true) : release(button, at: cursor, force: true)
            if ok { return drag ? .cancelledDrag : .released }
        }
        return .stillHeld
    }

    static func click(at point: CGPoint, right: Bool = false) {
        if right {
            let down = post(CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right)) {
                held = .right
                heldForDrag = false
            }
            guard down else { return }
            usleep(40_000)
            release(.right, at: point)
            return
        }
        mouseDown(at: point)
        usleep(40_000)
        mouseUp(at: point)
    }

    /// Continuous (trackpad-like) scroll with gesture phases, which is what swipe handlers listen for.
    /// It takes `duration`, and then as long as the momentum lasts.
    static func swipe(dx: Int32, dy: Int32, duration: Double, lift: Bool, momentum: Int) {
        let fingers = ScrollPulse.fingers(dx: dx, dy: dy, duration: duration)
        // As a trackpad says it, and a scroll view listens for it.
        post(.resting)
        let begin = Clock.now()
        for (index, pulse) in fingers.enumerated() {
            if lift || pulse != .lifted { post(pulse) }
            Clock.sleep(until: begin + duration * Double(index + 1) / Double(fingers.count))
        }
        for (index, pulse) in ScrollPulse.momentum(count: momentum, after: fingers).enumerated() {
            post(pulse)
            Clock.sleep(until: begin + duration + Double(index + 1) / ScrollPulse.rate)
        }
    }

    /// Lifts the fingers that a swipe with `lift` false left down.
    static func liftFingers() { post(.lifted) }

    private static func post(_ pulse: ScrollPulse) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: pulse.dy, wheel2: pulse.dx, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: pulse.phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: pulse.momentum)
        post(event)
    }

    /// Step `step`'s part of `total` split over `steps`: the difference of two rounded running
    /// totals, computed in 64 bits, so the parts always sum to `total`.
    static func share(of total: Int32, step: Int, steps: Int) -> Int32 {
        let total = Int64(total), steps = Int64(steps), step = Int64(step)
        func upTo(_ n: Int64) -> Int64 { (total * n) / steps }
        return Int32(upTo(step + 1) - upTo(step))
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
            post(event?.cgEvent)
            usleep(20_000)
        }
    }
}

/// One scroll event of a trackpad.
struct ScrollPulse: Equatable {
    var dx: Int32 = 0
    var dy: Int32 = 0
    /// 1 began, 2 changed, 4 ended; 0 once the fingers are up.
    var phase: Int64 = 0
    /// 1 began, 2 goes on, 3 ended; 0 while the fingers are down.
    var momentum: Int64 = 0

    /// How many a second. Slower ones would read as fingers that keep stopping.
    static let rate = 60.0
    static let lifted = ScrollPulse(phase: 4)
    static let resting = ScrollPulse(phase: 128)

    /// Fingers that come down, move evenly and lift. The moves add up to exactly `dx` and `dy`: each
    /// takes its share of the running total, so no remainder is lost.
    static func fingers(dx: Int32, dy: Int32, duration: Double) -> [ScrollPulse] {
        let moves = max(2, Int((duration * rate).rounded()))
        return (0..<moves).map { step in
            ScrollPulse(dx: Input.share(of: dx, step: step, steps: moves), dy: Input.share(of: dy, step: step, steps: moves), phase: step == 0 ? 1 : 2)
        } + [lifted]
    }

    /// The scrolling that goes on after the fingers lift: it starts at their last speed and dies away.
    static func momentum(count: Int, after fingers: [ScrollPulse]) -> [ScrollPulse] {
        guard count > 0, let last = fingers.last(where: { $0.phase == 2 }) else { return [] }
        return (0..<count).map { index in
            let share = pow(0.9, Double(index + 1))
            return ScrollPulse(dx: Int32((Double(last.dx) * share).rounded()), dy: Int32((Double(last.dy) * share).rounded()),
                               momentum: index == 0 ? 1 : index == count - 1 ? 3 : 2)
        }
    }
}
