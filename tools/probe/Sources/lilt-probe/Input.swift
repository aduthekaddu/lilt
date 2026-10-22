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

    /// The last changed delta of a swipe that has not lifted (`lift: false`), so `swipeEnd` can
    /// decay its momentum from the same movement.
    private static var restingDeltaX: Int32 = 0
    private static var restingDeltaY: Int32 = 0

    /// Continuous (trackpad-like) scroll with gesture phases, which is what swipe handlers listen for.
    /// The `steps` changes add up to exactly `dx` and `dy`: each takes its share of the running
    /// total, so no remainder is lost and a delta smaller than `steps` still scrolls.
    /// `lift: false` stops before the ended phase. `momentum` posts that many decaying events
    /// after the lift.
    static func swipe(dx: Int32, dy: Int32, steps: Int, duration: Double, lift: Bool = true, momentum: Int = 0) {
        let steps = max(1, steps)
        let plan = ScrollPlan.gesture(dx: dx, dy: dy, steps: steps, lift: lift)
        let begin = Clock.now()
        for (index, pulse) in plan.pulses.enumerated() {
            post(pulse)
            Clock.sleep(until: begin + duration * Double(index + 1) / Double(steps + 1))
        }
        if !lift, let last = plan.pulses.last {
            restingDeltaX = last.deltaX
            restingDeltaY = last.deltaY
            return
        }
        let baseX = share(of: dx, step: steps - 1, steps: steps)
        let baseY = share(of: dy, step: steps - 1, steps: steps)
        for pulse in ScrollPlan.momentum(count: momentum, baseX: baseX, baseY: baseY) { post(pulse) }
    }

    /// Posts the ended phase of a swipe left open with `lift: false`, then any momentum.
    static func swipeEnd(momentum: Int = 0) {
        post(ScrollPulse(deltaX: 0, deltaY: 0, phase: 4, momentum: 0))
        for pulse in ScrollPlan.momentum(count: momentum, baseX: restingDeltaX, baseY: restingDeltaY) { post(pulse) }
        restingDeltaX = 0
        restingDeltaY = 0
    }

    private static func post(_ pulse: ScrollPulse) {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: pulse.deltaY, wheel2: pulse.deltaX, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: pulse.continuous)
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

/// One posted scroll. `phase` is the CG scroll phase (1 began, 2 changed, 4 ended, 0 during
/// momentum). `momentum` is the CG momentum phase (0 none, 1 begin, 2 continue, 3 end).
struct ScrollPulse: Equatable {
    var deltaX: Int32
    var deltaY: Int32
    var phase: Int64
    var momentum: Int64
    var continuous: Int64 = 1
}

/// The scroll events a swipe step posts, without posting them. Tests check this; `Input` posts it.
struct ScrollPlan: Equatable {
    var pulses: [ScrollPulse]

    /// Began, the changes, and the ended phase unless `lift` is false. Deltas of the moving
    /// pulses sum to `dx` and `dy`. Momentum is not included; it follows the lift.
    static func gesture(dx: Int32, dy: Int32, steps: Int, lift: Bool) -> ScrollPlan {
        let steps = max(1, steps)
        let last = lift ? steps : steps - 1
        let pulses = (0...last).map { step in
            let phase: Int64 = step == 0 ? 1 : (step == steps ? 4 : 2)
            let deltaX = step == steps ? 0 : Input.share(of: dx, step: step, steps: steps)
            let deltaY = step == steps ? 0 : Input.share(of: dy, step: step, steps: steps)
            return ScrollPulse(deltaX: deltaX, deltaY: deltaY, phase: phase, momentum: 0)
        }
        return ScrollPlan(pulses: pulses)
    }

    /// `count` momentum events whose deltas decay by 0.6 from `base`. One event is a begin;
    /// more than one begins, continues, and ends.
    static func momentum(count: Int, baseX: Int32, baseY: Int32) -> [ScrollPulse] {
        guard count > 0 else { return [] }
        return (0..<count).map { index in
            let factor = pow(0.6, Double(index))
            let phase: Int64 = index == 0 ? 1 : (index == count - 1 ? 3 : 2)
            return ScrollPulse(deltaX: Int32((Double(baseX) * factor).rounded()),
                               deltaY: Int32((Double(baseY) * factor).rounded()),
                               phase: 0, momentum: phase)
        }
    }
}
