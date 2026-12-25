import AppKit
import ObjectiveC
import Testing
@testable import Lilt
import LiltCore

/// Hover over a peek through the real host view and tracking-area code. The panel stays off
/// screen. The pointer is a stand-in: `NSEvent.mouseLocation` is replaced and moves are handed to
/// the view, so no input is posted and the real pointer is never read.
@MainActor
@Suite("Hovering a peek", .serialized)
struct PeekHoverTests {
    /// The close button takes its own press: the host view does not turn it into a click on the
    /// island, and resting on it does not open the island first.
    @Test func restingOnThePeeksCloseButtonLeavesItThereToPress() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: true))
        let button = rig.controller.layout.peekDismissFrame()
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
        let button = island.controller.layout.peekDismissFrame()
        func becomes(shown: Bool) async throws -> Bool {
            let end = Date().addingTimeInterval(5)
            while try island.picture().hasLight(x: button.x, y: button.y, width: button.width, height: button.height) != shown {
                guard Date() < end else { return false }
                try await Task.sleep(for: .milliseconds(30))
            }
            return true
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
    private let pointer = PointerStandIn()
    private var point: NSPoint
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
        try #require(pointer.install())
        place()
        host.updateTrackingAreas()
        try #require(controller.model.pointer == .outside)
    }

    /// Presses the button where the pointer is, on the view AppKit would give the press to.
    /// (A panel that is not on screen passes no mouse events on itself.)
    func press() {
        time = max(time + 0.01, ProcessInfo.processInfo.systemUptime)
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
                                       timestamp: time, windowNumber: window.panel.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1)
        if let event { host.hitTest(host.convert(point, to: host.superview))?.mouseDown(with: event) }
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

    private func place() {
        pointer.location = window.panel.convertPoint(toScreen: host.convert(point, to: nil))
    }

    private func send() {
        place()
        // Moves are stamped after anything the view measured for itself.
        time = max(time, ProcessInfo.processInfo.systemUptime)
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: host.convert(point, to: nil), modifierFlags: [],
                                       timestamp: time, windowNumber: window.panel.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 0, pressure: 0)
        if let event { host.mouseMoved(with: event) }
    }

    func close() {
        controller.send(.command(.collapse))
        pointer.restore()
        window.panel.contentView = nil
        window.panel.close()
    }
}

/// Replaces `NSEvent.mouseLocation` for one test.
private final class PointerStandIn {
    var location = NSPoint.zero
    private var original: IMP?
    private var swapped: IMP?
    private var method: Method? { class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.mouseLocation)) }

    func install() -> Bool {
        guard let method else { return false }
        let block: @convention(block) (AnyObject) -> NSPoint = { [weak self] _ in self?.location ?? .zero }
        let imp = imp_implementationWithBlock(block)
        original = method_setImplementation(method, imp)
        swapped = imp
        return true
    }

    func restore() {
        guard let method, let original, let swapped else { return }
        method_setImplementation(method, original)
        imp_removeBlock(swapped)
        self.original = nil
        self.swapped = nil
    }
}
