import AppKit
import LiltCore
import SwiftUI

/// Hosting view that takes the first click: the panel is never key, and the first click on
/// the island should act rather than just focus the window.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The panel's content view. It owns the tracking area that turns the pointer into hover
/// events. Because the window server only routes mouse movement to the island's opaque
/// pixels, these events cost nothing while the pointer is elsewhere.
final class IslandHostView: NSView {
    private let controller: IslandController
    private let hosting: FirstMouseHostingView<IslandEnvironment>
    private var trackingArea: NSTrackingArea?
    private var target: IslandGeometry
    private var scrollMonitor: Any?
    private var swipe = SwipeAccumulator()
    private var intent = HoverIntent(restDuration: IslandBehavior().hoverDelay)
    private var restCheck: DispatchWorkItem?
    /// Whether the tracking area currently asks for mouse-moved events.
    private var tracksMoves = false

    init(controller: IslandController, actions: IslandActions, artwork: ArtworkProvider) {
        self.controller = controller
        target = controller.state.geometry
        hosting = FirstMouseHostingView(rootView: IslandEnvironment(state: controller.state, actions: actions, artwork: artwork) { [weak controller] event in
            controller?.send(event)
        })
        super.init(frame: .zero)
        // Layer-back the whole content view so updates travel as Core Animation commits
        // instead of redrawing and flushing the window's backing store.
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForDraggedTypes([.fileURL])
        // Scroll events only reach this app while the pointer is over the island's pixels,
        // so a local monitor is free the rest of the time.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if let direction = self.swipe.consume(event) { self.controller.send(.swipe(direction)) }
            return event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }

    func setTarget(_ geometry: IslandGeometry) {
        let oldRect = islandRect
        target = geometry
        if islandRect != oldRect || wantsMoves != tracksMoves { updateTrackingAreas() }
    }

    /// Call after the behaviour changes, so hover-to-open can start or stop asking for moves.
    func behaviorChanged() {
        if wantsMoves != tracksMoves { updateTrackingAreas() }
    }

    /// Mouse-moved samples only matter while resting could open the island.
    private var wantsMoves: Bool {
        controller.model.behavior.expandOnHover && controller.state.presentation.kind != .expanded
    }

    /// The island's rectangle in this view's coordinates (origin bottom-left, island hanging from the top).
    var islandRect: NSRect {
        let width = target.width + 2 * target.topRadius
        return NSRect(x: bounds.midX - width / 2, y: bounds.maxY - target.height, width: width, height: target.height)
    }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        tracksMoves = wantsMoves
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if tracksMoves { options.insert(.mouseMoved) }
        let area = NSTrackingArea(rect: islandRect.insetBy(dx: -1, dy: -1), options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    /// While the island is not open, a press anywhere on it opens it immediately (on mouse
    /// down, not up). Once open, clicks go to the SwiftUI controls inside.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if controller.state.presentation.kind != .expanded {
            return islandRect.contains(local) ? self : nil
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        controller.send(.clicked)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    var contextMenu: NSMenu?

    /// Accepts dropped files; returns whether any were kept.
    var onDrop: (([URL]) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller.send(.dragEntered)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    /// True while the drag watcher follows the current drag; it then decides when the drag has left.
    var dragExitIsWatched: () -> Bool = { false }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard !dragExitIsWatched() else { return }
        controller.send(.dragExited)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        controller.send(.dragEnded)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, onDrop?(urls) == true else {
            controller.send(.dragExited)
            return false
        }
        controller.send(.dropped)
        return true
    }

    override func mouseEntered(with event: NSEvent) {
        // A rebuilt tracking area re-sends "entered" while the pointer never left (for example
        // when the island breathes); restarting the intent then would lose the movement so far.
        if !intent.isTracking {
            intent.restDuration = controller.model.behavior.hoverDelay
            let point = event.locationInWindow
            intent.enter(x: point.x, y: point.y, at: event.timestamp)
        }
        controller.send(.pointerEntered)
    }

    override func mouseExited(with event: NSEvent) {
        intent.exit()
        restCheck?.cancel()
        restCheck = nil
        controller.send(.pointerExited)
    }

    override func mouseMoved(with event: NSEvent) {
        guard tracksMoves else { return }
        let point = event.locationInWindow
        if intent.move(x: point.x, y: point.y, at: event.timestamp) {
            controller.send(.pointerRested)
        } else {
            scheduleRestCheck()
        }
    }

    /// Moves stop arriving when the pointer stops, so a timer looks again at the deadline.
    /// One check is pending at a time; if the deadline moved later, it re-arms itself.
    private func scheduleRestCheck() {
        guard restCheck == nil, let deadline = intent.deadline else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restCheck = nil
                if self.intent.check(at: ProcessInfo.processInfo.systemUptime) {
                    self.controller.send(.pointerRested)
                } else {
                    self.scheduleRestCheck()
                }
            }
        }
        restCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: item)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Supplies the environment the island's views read.
struct IslandEnvironment: View {
    let state: IslandViewState
    let actions: IslandActions
    let artwork: ArtworkProvider
    let send: (IslandEvent) -> Void

    var body: some View {
        IslandRootView(state: state, send: send)
            .environment(\.islandActions, actions)
            .environment(\.artwork, artwork)
            .environment(\.islandPages, state.pages)
            .environment(\.islandMotion, state.motion)
            .environment(\.visualizerMode, state.visualizerMode)
    }
}

/// Turns a two-finger trackpad gesture into at most one vertical swipe per gesture.
struct SwipeAccumulator {
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var fired = false

    mutating func consume(_ event: NSEvent) -> SwipeDirection? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began) {
            dx = 0
            dy = 0
            fired = false
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            fired = false
            return nil
        }
        // Normalize to finger movement regardless of the natural scrolling setting.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        dx += event.scrollingDeltaX * sign
        dy += event.scrollingDeltaY * sign
        guard !fired else { return nil }
        if abs(dy) > 26, abs(dy) > abs(dx) * 1.2 {
            fired = true
            return dy > 0 ? .down : .up
        }
        // A sideways gesture does nothing, but it claims the gesture so drift can't fire a vertical swipe.
        if abs(dx) > 40, abs(dx) > abs(dy) * 1.2 {
            fired = true
        }
        return nil
    }
}
