import AppKit
import Testing
@testable import Lilt
import LiltCore

/// Hover over a peek through the real host view and tracking-area code. The panel stays off
/// screen. The pointer is a stand-in: the view's `mouseLocation` is replaced and moves are handed to
/// it, so no input is posted and the real pointer is never read.
@MainActor
@Suite("Hovering a peek", .serialized)
struct PeekHoverTests {
    /// The close button takes its own press: the host view does not turn it into a click on the
    /// island, and resting on it does not open the island first.
    @Test func restingOnThePeeksCloseButtonLeavesItThereToPress() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: true))
        let button = rig.controller.layout.peekDismissFrame(for: PointerRig.activity(actions: []))
        let centre = NSPoint(x: rig.host.bounds.midX + button.x + button.width / 2,
                             y: rig.host.bounds.maxY - button.y - button.height / 2)
        rig.jump(to: centre)
        rig.moveSlowly(for: 0.6, speed: 5)
        #expect(rig.controller.state.presentation.kind == .peek)
        #expect(rig.controller.state.hover == .inside)
        #expect(rig.host.hitTest(rig.host.convert(centre, to: rig.host.superview)) !== rig.host)
    }

    @Test func theCloseButtonShowsWhileThePointerIsOnThePeek() async throws {
        let island = DrawnIsland(MotionSystem())
        defer { island.close() }
        let button = island.controller.layout.peekDismissFrame(for: PointerRig.activity(actions: []))
        func becomes(shown: Bool) async throws -> Bool {
            try await until(looks: 170, every: .milliseconds(30)) {
                try island.picture().hasLight(x: button.x, y: button.y, width: button.width, height: button.height) == shown
            }
        }
        island.controller.send(.upsert(PointerRig.activity(actions: []), alert: true))
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await becomes(shown: false))
        island.controller.send(.pointerEntered)
        #expect(try await becomes(shown: true))
        #expect(island.controller.state.presentation.kind == .peek)
        island.controller.send(.pointerExited)
        #expect(try await becomes(shown: false))
        #expect(island.controller.state.presentation.kind == .peek)
    }

    @Test(arguments: [true, false])
    func twoFingersUpSendThePeekAway(naturalScrolling: Bool) throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: true))
        var swipe = SwipeAccumulator()
        // Fingers moving up scroll down with natural scrolling and up without it.
        let step: Int32 = naturalScrolling ? -8 : 8
        for index in 0..<6 {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(index == 0 ? 1 : 2))
            // The field behind `isDirectionInvertedFromDevice`, which has no public name.
            event.setIntegerValueField(CGEventField(rawValue: 137)!, value: naturalScrolling ? 1 : 0)
            let scroll = try #require(NSEvent(cgEvent: event))
            try #require(scroll.isDirectionInvertedFromDevice == naturalScrolling && scroll.hasPreciseScrollingDeltas)
            if let direction = swipe.consume(scroll) { rig.controller.send(.swipe(direction)) }
        }
        #expect(rig.controller.state.presentation.kind == .compact)
        #expect(rig.controller.model.activities[PointerRig.id] != nil)
    }

    /// The peek grows under a pointer that sat just below the notch. It opens only once the pointer moves and rests.
    @Test func aPeekThatGrewUnderThePointerOpensOnceThePointerMovesAndRests() throws {
        let rig = try PointerRig(below: 20)
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: true))
        #expect(rig.controller.state.presentation.kind == .peek)
        #expect(rig.controller.model.pointer == .inside)
        // Growing under a still pointer is not movement: no hover delay is running.
        #expect(rig.host.pendingWorkCount == 0)
        rig.moveSlowly(for: 0.2)
        #expect(rig.controller.state.presentation.kind == .peek)
        #expect(rig.host.pendingWorkCount == 1)
        rig.moveSlowly(for: 0.2)
        #expect(rig.controller.model.expansion == .expanded(page: .activity(PointerRig.id), origin: .hover))
    }

    /// The pointer came so fast that AppKit has one thing to say about it: that it is there, as an entry or as a move.
    @Test(arguments: [true, false])
    func aPointerThrownOntoTheNotchOpensIt(asEntry: Bool) async throws {
        let rig = try PointerRig(below: 300)
        defer { rig.close() }
        let place = NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.maxY - 1)
        asEntry ? rig.cross(to: place) : rig.jump(to: place)
        #expect(rig.controller.model.pointer == .inside)
        try await until { rig.controller.model.isExpanded }
        #expect(rig.controller.model.expansion == .expanded(page: .home, origin: .hover))
    }

    /// AppKit reports a pointer under another window as gone, and as back when the window is.
    @Test(arguments: [true, false]) func aPointerThatAWindowCoveredForAMomentHasNotMoved(onPeek: Bool) throws {
        let rig = try PointerRig(below: 300)
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: onPeek))
        rig.cross(to: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        #expect(rig.host.pendingWorkCount == 1)
        try rig.reportLeaving()
        try rig.reportEntering(at: rig.point)
        #expect(rig.controller.model.pointer == .inside)
        #expect(rig.host.pendingWorkCount == 0, "no rest has begun")
    }

    /// Thrown away from the island and back, the pointer ends at the very same point of the screen's edge.
    @Test func aPointerThatComesBackToTheSamePlaceOpensIt() async throws {
        let rig = try PointerRig(below: 300)
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(hoverDelay: 0.05, haptics: false)))
        rig.host.behaviorChanged()
        let place = NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.maxY - 1), away = rig.point
        rig.cross(to: place)
        rig.cross(to: away)
        #expect(rig.controller.model.pointer == .outside)
        rig.cross(to: place)
        #expect(await until { rig.controller.model.isExpanded })
    }

    /// Opening would take the button away just before it is pressed.
    @Test func restingOnThePeeksButtonLeavesItThereToPress() throws {
        let rig = try PointerRig(below: 20)
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: [ActivityAction(id: "eject", title: "Eject", symbol: "eject.fill")]), alert: true))
        let button = rig.controller.layout.peekActionFrame()
        rig.jump(to: NSPoint(x: rig.host.bounds.midX + button.x + button.width / 2 - 8,
                             y: rig.host.bounds.maxY - button.y - button.height / 2))
        rig.moveSlowly(for: 0.6)
        #expect(rig.controller.state.presentation.kind == .peek)
        // Off the button, the same peek opens.
        rig.jump(to: NSPoint(x: rig.host.bounds.midX - 40, y: rig.host.bounds.maxY - button.y - button.height / 2))
        rig.moveSlowly(for: 0.6)
        #expect(rig.controller.model.expansion == .expanded(page: .activity(PointerRig.id), origin: .hover))
    }

    /// The rest that the button swallowed must not use up the only one a slow, unbroken movement gets.
    @Test func driftingOffTheButtonOntoThePeekOpensIt() throws {
        let rig = try PointerRig(below: 20)
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: [ActivityAction(id: "eject", title: "Eject", symbol: "eject.fill")]), alert: true))
        let button = rig.controller.layout.peekActionFrame()
        rig.jump(to: NSPoint(x: rig.host.bounds.midX + button.x + 20,
                             y: rig.host.bounds.maxY - button.y - button.height / 2))
        // Leaves the button's left edge after 0.5 s, later than the first rest.
        rig.moveSlowly(for: 0.45, speed: -40)
        #expect(rig.controller.state.presentation.kind == .peek)
        rig.moveSlowly(for: 0.5, speed: -40)
        #expect(rig.controller.model.expansion == .expanded(page: .activity(PointerRig.id), origin: .hover))
    }
}

/// The island's real panel and host view, off screen, with a pointer the test moves.
@MainActor
final class PointerRig {
    static let id: ActivityID = "drive"

    let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                      behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    let window: IslandWindow
    private(set) var point: NSPoint
    private var time = ProcessInfo.processInfo.systemUptime

    var host: IslandHostView { window.host }

    static func activity(actions: [ActivityAction]) -> Activity {
        Activity(id: id, source: "drives", priority: .active,
                 content: .generic(GenericContent(title: "Backup connected", symbol: "externaldrive.fill", actions: actions)),
                 startedAt: Date())
    }

    /// The pointer starts this far below the resting island, on its centre line.
    init(below distance: CGFloat = 20) throws {
        _ = NSApplication.shared
        window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        window.panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.host.layoutSubtreeIfNeeded()
        point = NSPoint(x: window.host.bounds.midX, y: window.host.islandRect.minY - distance)
        host.mouseLocation = { [unowned self] in window.panel.convertPoint(toScreen: host.convert(point, to: nil)) }
        host.updateTrackingAreas()
        try #require(controller.model.pointer == .outside)
    }

    /// Presses the button where the pointer is, on the view AppKit would give the press to.
    /// (A panel that is not on screen passes no mouse events on itself.)
    func press(rightButton: Bool = false) {
        time = max(time + 0.01, ProcessInfo.processInfo.systemUptime)
        let event = NSEvent.mouseEvent(with: rightButton ? .rightMouseDown : .leftMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
                                       timestamp: time, windowNumber: window.panel.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1)
        guard let event, let view = host.hitTest(host.convert(point, to: host.superview)) else { return }
        rightButton ? view.rightMouseDown(with: event) : view.mouseDown(with: event)
    }

    /// Moves the pointer over the open island, where AppKit reports only the tracking areas it leaves and comes to.
    func cross(to destination: NSPoint) {
        let start = point
        point = destination
        time = max(time + 1.0 / 120, ProcessInfo.processInfo.systemUptime)
        for area in host.trackingAreas where area.owner === host {
            let wasIn = NSMouseInRect(start, area.rect, false), isIn = NSMouseInRect(destination, area.rect, false)
            guard wasIn != isIn, let event = NSEvent.enterExitEvent(with: isIn ? .mouseEntered : .mouseExited, location: host.convert(point, to: nil),
                                                                   modifierFlags: [], timestamp: time, windowNumber: window.panel.windowNumber,
                                                                   context: nil, eventNumber: 0, trackingNumber: unsafeBitCast(area, to: Int.self),
                                                                   userData: nil) else { continue }
            isIn ? host.mouseEntered(with: event) : host.mouseExited(with: event)
        }
    }

    /// AppKit says the pointer came onto the island at `place`, and it is not there: it never was, or it has gone on
    /// to `now`.
    func reportEntering(at place: NSPoint, now: NSPoint? = nil) throws {
        if let now { point = now }
        host.mouseEntered(with: try report(.mouseEntered, at: place))
    }

    /// AppKit says the pointer left, and it is where it was: a window covers the island.
    func reportLeaving() throws { host.mouseExited(with: try report(.mouseExited, at: point)) }

    private func report(_ kind: NSEvent.EventType, at place: NSPoint) throws -> NSEvent {
        time = max(time + 1.0 / 120, ProcessInfo.processInfo.systemUptime)
        let area = try #require(host.trackingAreas.first { $0.owner === host && NSMouseInRect(place, $0.rect, false) })
        return try #require(NSEvent.enterExitEvent(
            with: kind, location: host.convert(place, to: nil), modifierFlags: [], timestamp: time,
            windowNumber: window.panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil))
    }

    /// What the island draws at the pointer.
    func pixel() throws -> NSColor {
        let area = NSRect(x: point.x.rounded(.down), y: point.y.rounded(.down) - 1, width: 1, height: 1)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: area))
        host.cacheDisplay(in: area, to: rep)
        return try #require(rep.colorAt(x: 0, y: 0))
    }

    func jump(to destination: NSPoint) {
        point = destination
        time += 1.0 / 120
        send()
    }

    /// Drifts sideways without a pause, by default right at 40 pt/s, well under the speed that
    /// counts as moving through.
    func moveSlowly(for duration: TimeInterval, speed: Double = 40) {
        for _ in 0..<Int((duration * 120).rounded()) {
            time += 1.0 / 120
            point.x += speed / 120
            send()
        }
    }

    private func send() {
        // Moves are stamped after anything the view measured for itself.
        time = max(time, ProcessInfo.processInfo.systemUptime)
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: host.convert(point, to: nil), modifierFlags: [],
                                       timestamp: time, windowNumber: window.panel.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 0, pressure: 0)
        if let event { host.mouseMoved(with: event) }
    }

    func close() {
        controller.send(.command(.collapse))
        window.panel.contentView = nil
        window.panel.close()
    }
}
