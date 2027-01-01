import AppKit
import LiltCore
import SwiftUI

/// Hosting view that takes the first click. A click on the island acts even when the panel
/// is not yet key, and an unused key does not beep once the panel is.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func noResponder(for eventSelector: Selector) {
        if eventSelector == #selector(NSResponder.keyDown(with:)) { return }
        super.noResponder(for: eventSelector)
    }
}

/// The panel's content view. It owns the tracking area that turns the pointer into hover
/// events. Because the window server only routes mouse movement to the island's opaque
/// pixels, these events cost nothing while the pointer is elsewhere.
final class IslandHostView: NSView {
    private let controller: IslandController
    private let hosting: FirstMouseHostingView<IslandEnvironment>
    private let footholdView = FootholdView()
    /// One over the island, and one over each bubble or the pointer's foothold while there is one.
    private var installedAreas: [NSTrackingArea] = []
    private var target: IslandGeometry
    private var eventMonitor: Any?
    private var presentsMenu = false
    private var viewMenu: NSMenu?
    /// The window whose click or key opened a menu; nil when VoiceOver opened it. Tests replace it.
    var menuSource: () -> NSWindow? = { NSApp.currentEvent?.window }
    private var swipe = SwipeAccumulator()
    private var scrollsText = false
    private var reading = Reading.byAppKit
    /// The fingers of this gesture go from agent to agent.
    private var slidesAgents = false
    /// The mouse buttons held down. Tests replace it.
    var pressedButtons: () -> Int = { NSEvent.pressedMouseButtons }
    private var tracker = PointerTracker(restDuration: IslandBehavior().hoverDelay)
    private var restCheck: DispatchWorkItem?
    private(set) var restCheckTime = TimeInterval.infinity
    private var stepAsideCheck: Timer?
    /// Looks for the key while the pointer lies still on the closed island, until `keyWatchEnd`.
    private var keyWatch: Timer?
    private var keyWatchEnd = 0.0
    private static let keyWatchTime: TimeInterval = 8
    /// The keys held down. Tests replace it.
    var heldKeys: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// Whether the tracking areas currently ask for mouse-moved events.
    private var tracksMoves = false
    /// Set while the panel hides and shows itself to give up key status. Enter, exit and
    /// move reports in that gap describe the hide, not the pointer.
    private var pointerReportsHeld = false
    private var pointerHoldGeneration: UInt64 = 0
    private static let areaKey = "area"
    private static let bubbleKey = "bubble"
    private static let leftBubbleKey = "leftBubble"

    /// The view that owns keyboard focus while the panel is key.
    var focusTarget: NSView { hosting }

    /// Ignores pointer reports until `releasePointerReports` is called with the same generation.
    func holdPointerReports() -> UInt64 {
        pointerHoldGeneration &+= 1
        pointerReportsHeld = true
        return pointerHoldGeneration
    }

    /// A newer hold wins. The matching release measures the pointer once, which is not movement.
    func releasePointerReports(generation: UInt64) {
        guard generation == pointerHoldGeneration, pointerReportsHeld else { return }
        pointerReportsHeld = false
        reconcilePointer()
    }

    init(controller: IslandController, actions: IslandActions, artwork: ArtworkProvider, companion: CompanionModel? = nil,
         menus: NotificationCenter = .default) {
        self.controller = controller
        target = controller.state.geometry
        hosting = FirstMouseHostingView(rootView: IslandEnvironment(state: controller.state, actions: actions, artwork: artwork, companion: companion) { [weak controller] event in
            controller?.send(event)
        })
        super.init(frame: .zero)
        menus.addObserver(self, selector: #selector(viewMenuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        menus.addObserver(self, selector: #selector(viewMenuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        // Layer-back the whole content view so updates travel as Core Animation commits
        // instead of redrawing and flushing the window's backing store.
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        footholdView.isHidden = true
        addSubview(footholdView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForDraggedTypes([.fileURL])
        controller.everyFrame = { [weak self] in self?.everyFrame($0) }
        // These events only reach this app while the pointer is over the island's pixels, so a
        // local monitor is free the rest of the time.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .leftMouseDown {
                self.pressedCover(at: self.convert(event.locationInWindow, from: nil))
            } else if event.type == .leftMouseUp {
                // A press opens the island, and AppKit does not track an area installed during a press:
                // a pointer that then jumped out (a pen, screen sharing) was never seen leaving.
                self.updateTrackingAreas()
            } else if self.scrolled(event) {
                return nil
            }
            return event
        }
    }

    /// Draws along with the screen the island is on, for as long as a page glides.
    private func everyFrame(_ draw: @escaping (TimeInterval) -> Void) -> () -> Void {
        let frames = FrameClock(draw)
        let link = displayLink(target: frames, selector: #selector(FrameClock.tick(_:)))
        link.preferredFrameRateRange = FramePace.glide.range()
        link.add(to: .main, forMode: .common)
        return { link.invalidate() }
    }

    /// Two fingers moved on the trackpad. Which way they go decides whether they slide the open pages, go from agent to
    /// agent, or open and close the island. Returns whether the views below must not hear of it.
    @discardableResult
    func scrolled(_ event: NSEvent, at point: NSPoint? = nil) -> Bool {
        if event.phase.contains(.mayBegin) {
            // Fingers rest on the trackpad. A scroll view that hears of it takes what they do next.
            reading = .not
            return true
        }
        if startsSlide(event), controller.model.isExpanded { controller.pageSwipeBegan(at: event.timestamp) }
        if controller.model.pageSwipe.isHeld { slide(event) { .pageSwipe($0) } }
        if event.phase.contains(.began) {
            let point = point ?? event.locationInWindow
            let scroll = scrollView(at: point)
            scrollsText = scroll.map(hasMore) ?? false
            slidesAgents = slidesAgents(at: point)
            reading = scroll.map { !scrollsText ? .not : controller.model.pageSwipe.isHeld ? .waits($0, moved: 0) : .goes($0) } ?? .byAppKit
        } else if event.phase.isEmpty, event.momentumPhase.isEmpty {
            // A mouse wheel has no fingers that came down anywhere.
            slidesAgents = false
            reading = .byAppKit
        }
        if slidesAgents {
            if startsSlide(event) { controller.agentSwipeBegan(at: event.timestamp) }
            if controller.model.agentSwipe.isHeld { slide(event) { .agentSwipe($0) } }
            // The faces are in a list of their own, which would scroll under the same fingers.
            return event.hasPreciseScrollingDeltas
        }
        if !scrollsText {
            // The island let go of them by itself, so they pull again from where they are.
            if swipe.pull != 0, controller.model.pull == 0 { swipe = SwipeAccumulator() }
            if let direction = swipe.consume(event, allowHorizontal: !controller.model.isExpanded) {
                controller.send(.swipe(direction))
            } else if swipe.pull != controller.model.pull {
                controller.send(.pull(swipe.pull))
            }
        }
        return read(event)
    }

    /// Who moves the text under the fingers. AppKit's own scrolling takes a gesture it hears of for itself, and the
    /// one after it: the page under it would stop after its first points. So it hears of none, and the text is moved here.
    private enum Reading {
        /// A mouse wheel, or nothing under the fingers that scrolls.
        case byAppKit
        /// Until the fingers go up or down, this far by now: sideways they take the page.
        case waits(NSScrollView, moved: CGFloat)
        case goes(NSScrollView)
        case not
    }

    /// Returns whether the views below must not hear of the event.
    private func read(_ event: NSEvent) -> Bool {
        switch reading {
        case .byAppKit:
            return false
        case .waits(let scroll, let before):
            let moved = before + event.scrollingDeltaY
            if controller.model.pageSwipe.isSliding {
                reading = .not
            } else if controller.model.pageSwipe.isHeld {
                reading = .waits(scroll, moved: moved)
            } else {
                // The page let go, or the fingers lifted before they had gone far enough for one.
                reading = .goes(scroll)
                scroll.flashScrollers()
                move(scroll, by: moved)
            }
        case .goes(let scroll):
            move(scroll, by: event.scrollingDeltaY)
        case .not:
            break
        }
        return true
    }

    private func move(_ scroll: NSScrollView, by distance: CGFloat) {
        let text = scroll.contentView
        var place = text.bounds
        place.origin.y += text.isFlipped ? -distance : distance
        text.scroll(to: text.constrainBoundsRect(place).origin)
        scroll.reflectScrolledClipView(text)
    }

    /// Whether the fingers are where they go from agent to agent. A long request is read there instead, but not on the faces.
    private func slidesAgents(at point: NSPoint) -> Bool {
        guard controller.model.agentsCanSwipe else { return false }
        let place = convert(point, from: nil)
        switch controller.layout.agentPart(x: place.x - bounds.midX, y: isFlipped ? place.y : bounds.maxY - place.y) {
        case .name: return false
        case .card: return !scrollsText
        case .faces: return true
        }
    }

    /// The scroll view under the fingers, the one with more to show if there are several.
    private func scrollView(at point: NSPoint) -> NSScrollView? {
        func search(_ view: NSView) -> [NSScrollView] {
            let own = (view as? NSScrollView).flatMap { $0.bounds.contains($0.convert(point, from: nil)) ? $0 : nil }
            return (own.map { [$0] } ?? []) + view.subviews.flatMap(search)
        }
        let found = search(hosting)
        return found.first(where: hasMore) ?? found.first
    }

    /// Whether moving the fingers up reads on, and so does not close the island.
    private func hasMore(_ scroll: NSScrollView) -> Bool {
        (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 1
    }

    /// Whether fingers come down here to slide something. A button held down drags the track's slider or a file out of the shelf.
    private func startsSlide(_ event: NSEvent) -> Bool {
        event.hasPreciseScrollingDeltas && event.phase.contains(.began) && pressedButtons() == 0
    }

    /// Hands what the fingers hold, a page or an agent, their movement. Momentum is not theirs: they have lifted by then.
    private func slide(_ event: NSEvent, as touch: (SwipeTouch) -> IslandEvent) {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        // As every scroll view does: the page goes with the fingers under natural scrolling, and against them without it.
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            controller.send(touch(.moved(x: event.scrollingDeltaX, y: event.scrollingDeltaY, at: event.timestamp)))
        }
        if event.phase.contains(.ended) {
            controller.send(touch(.lifted(at: event.timestamp)))
        } else if event.phase.contains(.cancelled) {
            controller.send(touch(.cancelled))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        stepAsideCheck?.invalidate()
        keyWatch?.invalidate()
    }

    func setTarget(_ geometry: IslandGeometry) {
        let oldRects = [islandRect, bubbleRect, leftBubbleRect, footholdRect]
        let pointer = pointerLocation, wasOnPage = pointer.map(part(at:)) == .inside
        var geometry = geometry
        geometry.foothold = foothold(on: geometry)
        target = geometry
        if wasOnPage, pointer.map(part(at:)) == .outside, controller.model.isExpanded, !pointerReportsHeld { controller.send(.pointerLeftBehind) }
        if [islandRect, bubbleRect, leftBubbleRect, footholdRect] != oldRects || wantsMoves != tracksMoves { updateTrackingAreas() }
    }

    /// The pointer's foothold with this page. A pointer on the page gets one as a swipe lets go: when the page it goes
    /// to does not reach the pointer, and when that one does but its outline still has to come back. It keeps it until
    /// the page is drawn in its place and reaches it where it is now, which can be elsewhere on the foothold than where it lay.
    private func foothold(on page: IslandGeometry) -> Foothold? {
        guard let point = pointerLocation else { return page.foothold }
        let place = place(of: point)
        let pointer = Foothold(x: place.x, y: place.y)
        return switch (page.foothold, controller.model.pageSwipe) {
        case (let foothold?, .idle) where !controller.isShapeMoving: IslandShape(page).reaches(pointer) ? nil : foothold
        case (let foothold?, _): foothold
        case (nil, .settling) where part(at: point) == .inside:
            IslandShape(page).reaches(pointer) && IslandShape(controller.state.geometry).reaches(pointer) ? nil : pointer
        case (nil, _): nil
        }
    }

    /// Call after the behaviour changes, so hover-to-open can start or stop asking for moves
    /// and a new hover delay applies to a rest already in progress.
    func behaviorChanged() {
        if wantsMoves != tracksMoves { updateTrackingAreas() }
        readHoverRules()
        // The pending check was timed for the old deadline; if the new one has already
        // passed, this fires it now.
        restCheck?.cancel()
        restCheck = nil
        deliver(tracker.check(at: ProcessInfo.processInfo.systemUptime))
    }

    private func readHoverRules() {
        let behavior = controller.model.behavior
        tracker.setRestDuration(behavior.hoverDelay)
        tracker.setTopEdge(behavior.guardsTopEdge ? bounds.maxY : nil)
    }

    /// Mouse-moved samples matter while resting could open the island, while a key held on it makes it step
    /// aside, and next to a bubble: its tracking area is a square, so only moves tell when the pointer crosses
    /// the circle's edge.
    private var wantsMoves: Bool {
        let behavior = controller.model.behavior
        return (behavior.expandOnHover || behavior.stepAside != .none || target.bubble != nil || target.leftBubble != nil)
            && controller.state.presentation.kind != .expanded
    }

    /// The island's rectangle in this view's coordinates (origin bottom-left, island hanging from the top).
    var islandRect: NSRect {
        let width = target.width + 2 * target.topRadius
        return NSRect(x: bounds.midX - width / 2, y: bounds.maxY - target.height, width: width, height: target.height)
    }

    /// Where a pointer counts as on the island. Next to a bubble it ends at the wing's straight
    /// edge and leaves out the top corner's flare, so the clear space between them is neither's.
    private var islandArea: NSRect {
        var area = islandRect
        if target.leftBubble != nil {
            area.origin.x += target.topRadius
            area.size.width -= target.topRadius
        }
        if target.bubble != nil {
            area.size.width -= target.topRadius
        }
        return area.insetBy(dx: -1, dy: -1)
    }

    /// The square around the right bubble, or nil without one.
    private var bubbleRect: NSRect? {
        target.bubble.map { square($0.diameter, x: $0.x, y: $0.y) }
    }

    /// The square around the left bubble, or nil without one.
    private var leftBubbleRect: NSRect? {
        target.leftBubble.map { square($0.diameter, x: $0.x, y: $0.y) }
    }

    /// The pointer's foothold, or nil without one.
    private var footholdRect: NSRect? {
        target.foothold.map { square(Foothold.side, x: $0.x, y: $0.y) }
    }

    /// A square in this view with its centre where `IslandGeometry` has it: from the island's horizontal centre and top edge.
    private func square(_ side: Double, x: Double, y: Double) -> NSRect {
        NSRect(x: bounds.midX + x - side / 2, y: bounds.maxY - y - side / 2, width: side, height: side)
    }

    /// The other way round: where a point of this view is in an `IslandGeometry`.
    private func place(of point: NSPoint) -> (x: Double, y: Double) { (point.x - bounds.midX, bounds.maxY - point.y) }

    /// The part of the island at a point: each bubble's circle, not its square, and nothing in the clear
    /// space between a bubble and its wing. A foothold can lie partly on the page, and the pointer keeps it there.
    private func part(at point: NSPoint) -> Pointer {
        let place = place(of: point)
        if let foothold = target.foothold, foothold.contains(x: place.x, y: place.y) { return .onFoothold(foothold) }
        if islandArea.contains(point) { return .inside }
        if let bubbleRect, hypot(point.x - bubbleRect.midX, point.y - bubbleRect.midY) <= bubbleRect.width / 2 + 1 { return .onBubble }
        if let leftBubbleRect, hypot(point.x - leftBubbleRect.midX, point.y - leftBubbleRect.midY) <= leftBubbleRect.width / 2 + 1 { return .onLeftBubble }
        return .outside
    }

    override func updateTrackingAreas() {
        installedAreas.forEach(removeTrackingArea)
        tracksMoves = wantsMoves
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if tracksMoves { options.insert(.mouseMoved) }
        let id = NSNumber(value: tracker.newArea())
        installedAreas = [NSTrackingArea(rect: islandArea, options: options, owner: self,
                                         userInfo: [Self.areaKey: id])]
        if let bubbleRect {
            installedAreas.append(NSTrackingArea(rect: bubbleRect, options: options, owner: self,
                                                 userInfo: [Self.areaKey: id, Self.bubbleKey: true]))
        }
        if let leftBubbleRect {
            installedAreas.append(NSTrackingArea(rect: leftBubbleRect, options: options, owner: self,
                                                 userInfo: [Self.areaKey: id, Self.leftBubbleKey: true]))
        }
        if let footholdRect {
            installedAreas.append(NSTrackingArea(rect: footholdRect, options: options, owner: self, userInfo: [Self.areaKey: id]))
            footholdView.frame = footholdRect
        }
        footholdView.isHidden = footholdRect == nil
        installedAreas.forEach(addTrackingArea)
        super.updateTrackingAreas()
        // AppKit sends no exit when an area shrinks away from a still pointer.
        reconcilePointer()
    }

    /// Pending work this view holds, for the debug interface's leak checks.
    var pendingWorkCount: Int { restCheck == nil ? 0 : 1 }

    /// Tells the tracker and the reducer where the pointer really is, measured against the
    /// current shapes. Counts as movement only if the pointer `moved` to be here.
    private func reconcilePointer(moved: Bool = false) {
        guard !pointerReportsHeld else { return }
        // Time first, then position: the boundary is never later than the position it describes,
        // so a move made between the two reads is not dropped as stale.
        let time = ProcessInfo.processInfo.systemUptime
        guard let point = pointerLocation else { return }
        readHoverRules()
        deliver(tracker.reconcile(on: part(at: point), x: point.x, y: point.y, at: time, reducer: controller.model.pointer, moved: moved))
    }

    /// Where the pointer is on the screen. Tests replace it.
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }

    /// Where the pointer is now, in this view's coordinates.
    private var pointerLocation: NSPoint? {
        window.map { convert($0.convertPoint(fromScreen: mouseLocation()), from: nil) }
    }

    private var isPointerOnPeekButton: Bool {
        guard let point = pointerLocation else { return false }
        return peekButtonRects.contains { $0.contains(point) }
    }

    /// Sends the tracker's event, if any, and keeps the rest check in step with its deadline.
    /// A rest on one of a peek's buttons is withdrawn: the user is about to press the button, and
    /// opening the island would take it away. So is one while two fingers pull, and one with the key held that makes
    /// the island step aside. Moving on can lead to another rest.
    private func deliver(_ event: IslandEvent?) {
        if event == .pointerRested, isPointerOnPeekButton || controller.model.pull != 0 || stepsAside() {
            tracker.withdrawRest()
        } else if let event {
            controller.send(event)
        }
        if tracker.deadline == nil {
            restCheck?.cancel()
            restCheck = nil
        } else {
            scheduleRestCheck()
        }
    }

    private func areaID(of event: NSEvent) -> UInt64? {
        (event.trackingArea?.userInfo?[Self.areaKey] as? NSNumber)?.uint64Value
    }

    private func areaPart(of event: NSEvent) -> Pointer {
        if event.trackingArea?.userInfo?[Self.bubbleKey] != nil { return .onBubble }
        if event.trackingArea?.userInfo?[Self.leftBubbleKey] != nil { return .onLeftBubble }
        return .inside
    }

    /// Whether a point is on the pointer's foothold and off the page as it is drawn now. A click there is
    /// one outside the island.
    private func isBesidePage(_ point: NSPoint) -> Bool {
        guard case .onFoothold = part(at: point) else { return false }
        return !isOnIsland(point)
    }

    /// Whether the island, as it is drawn now, covers a point.
    private func isOnIsland(_ point: NSPoint) -> Bool {
        let place = place(of: point)
        return IslandShape(controller.state.geometry).reaches(x: place.x, y: place.y)
    }

    /// While the island is not open, a press anywhere on it or its bubbles opens it immediately (on
    /// mouse down, not up), except on a peek's buttons. Once open, clicks go to the SwiftUI
    /// controls inside.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if controller.state.presentation.kind != .expanded {
            if peekButtonRects.contains(where: { $0.contains(local) }) { return super.hitTest(point) }
            switch part(at: local) {
            case .inside, .onBubble, .onLeftBubble: return self
            // Beside a bubble the flare of the island's corner is a part of it where it is drawn.
            case .outside, .onFoothold: return isOnIsland(local) ? self : nil
            }
        }
        return isBesidePage(local) ? self : super.hitTest(point)
    }

    /// The peek's close button and the action buttons it has, in this view's coordinates.
    /// Empty without a peek.
    private var peekButtonRects: [NSRect] {
        guard case .peek(let activity, _, _) = controller.state.presentation else { return [] }
        let layout = controller.layout
        let frames = [layout.peekDismissFrame(for: activity)] + layout.peekActionFrames(for: activity)
        return frames.map { NSRect(x: bounds.midX + $0.x, y: bounds.maxY - $0.y - $0.height, width: $0.width, height: $0.height) }
    }

    /// Hides the closed island while the user holds the key for it, so that what is under it gets the pointer and
    /// the clicks. A hidden island hears of nothing, so a slow look at the key says when it is back.
    private func stepsAside() -> Bool {
        guard controller.state.presentation.kind != .expanded, holdsStepAsideKey else { return false }
        controller.send(.suppress(.steppedAside, true))
        // The time spent here was not for the island, also if the key is up again in a moment.
        tracker.withdrawRest()
        restCheck?.cancel()
        restCheck = nil
        guard stepAsideCheck == nil else { return true }
        let check = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.lookAtStepAsideKey()
            }
        }
        RunLoop.main.add(check, forMode: .common)
        stepAsideCheck = check
        return true
    }

    private var holdsStepAsideKey: Bool {
        switch controller.model.behavior.stepAside {
        case .none: false
        case .option: heldKeys().contains(.option)
        case .control: heldKeys().contains(.control)
        case .command: heldKeys().contains(.command)
        }
    }

    /// The key can go down after the pointer came to rest. No event says so without a permission, and a click
    /// would then reach the island. So the key is looked at for a while after each move, and not for a pointer
    /// that was left there.
    private func watchKey() {
        guard controller.model.behavior.stepAside != .none, controller.state.presentation.kind != .expanded else { return }
        keyWatchEnd = ProcessInfo.processInfo.systemUptime + Self.keyWatchTime
        guard keyWatch == nil else { return }
        let watch = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.lookForKey(at: ProcessInfo.processInfo.systemUptime)
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        keyWatch = watch
    }

    var isWatchingKey: Bool { keyWatch != nil }

    func lookForKey(at time: TimeInterval) {
        guard keyWatch != nil else { return }
        let isOnIsland = pointerLocation.map { part(at: $0) != .outside } ?? false
        guard isOnIsland, time < keyWatchEnd, controller.state.presentation.kind != .expanded, !stepsAside() else {
            keyWatch?.invalidate()
            keyWatch = nil
            return
        }
    }

    /// Brings the island back once the key is up.
    func lookAtStepAsideKey() {
        guard stepAsideCheck != nil, !holdsStepAsideKey else { return }
        stepAsideCheck?.invalidate()
        stepAsideCheck = nil
        controller.send(.suppress(.steppedAside, false))
    }

    override func mouseDown(with event: NSEvent) {
        guard !stepsAside() else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard !isBesidePage(point) else { return controller.send(.clickedOutside) }
        // A click beside a text field finishes it, as anywhere on the Mac, and does not close the island.
        guard !controller.model.isEditing else {
            window?.makeFirstResponder(hosting)
            return
        }
        let part = part(at: point), wasExpanded = controller.model.isExpanded
        let pulled = controller.model.pullable(from: part, isLeadingHalf: point.x < bounds.midX)
        let click: IslandEvent = switch part {
        case .onBubble: .clickedBubble
        case .onLeftBubble: .clickedLeftBubble
        default: .clicked
        }
        controller.send(click)
        if let pulled { onPress?(pulled, wasExpanded ? nil : click) }
    }

    /// The mouse went down on an activity that can be pulled out (`PieceController.pressed`), and what that opened.
    var onPress: ((ActivityID, IslandEvent?) -> Void)?

    /// The cover on the open page is a button, so its press does not come here by itself.
    private func pressedCover(at point: NSPoint) {
        guard case .expanded(_, let activity?, nil) = controller.state.presentation, case .nowPlaying = activity.content else { return }
        let size = controller.layout.openSize, side = MorphMetrics.size(.artwork, template: .nowPlaying, stage: .expanded, openSize: size).width
        let cover = NSRect(x: islandRect.minX + target.topRadius + size.scale(IslandLayout.pageInset),
                           y: bounds.maxY - controller.layout.notch.height - size.scale(IslandLayout.pageTop) - side, width: side, height: side)
        if cover.contains(point) { onPress?(activity.id, nil) }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !isBesidePage(convert(event.locationInWindow, from: nil)) else { return controller.send(.clickedOutside) }
        guard let menu = contextMenu else { return }
        // The rows sit outside the island. Without the same tracking the page menu and the
        // output menu report, moving onto a row closes the island under this menu.
        // Settings, Hide and Quit run inside the loop, before the close is reported.
        trackMenu { runContextMenu(menu, event, self) }
    }

    /// The keyboard and VoiceOver can float the activity or put all pieces back with nil.
    var onFloat: ((ActivityID?) -> Void)?

    override func isAccessibilityElement() -> Bool { controller.model.isExpanded }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Lilt" }

    /// The open island keeps the actions within reach even when a floating window cannot take the keyboard.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let model = controller.model
        guard model.isExpanded, !model.isEditing, onFloat != nil else { return nil }
        var actions: [NSAccessibilityCustomAction] = []
        if let id = model.pullable(from: .inside) {
            actions.append(NSAccessibilityCustomAction(name: "Float Activity") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onFloat = self.onFloat, self.controller.model.isExpanded, !self.controller.model.isEditing,
                          self.controller.model.pullable(from: .inside) == id else { return false }
                    onFloat(id)
                    return true
                }
            })
        }
        if hasPieces {
            actions.append(NSAccessibilityCustomAction(name: "Put All Back") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onFloat = self.onFloat, self.controller.model.isExpanded, !self.controller.model.isEditing, self.hasPieces else { return false }
                    onFloat(nil)
                    return true
                }
            })
        }
        return actions
    }

    private var hasPieces: Bool {
        let activities = controller.model.activities
        return activities.loose.contains { activities[$0] != nil }
    }

    /// A press on the closed island from an accessibility client opens it. Child controls
    /// keep their own actions, and a press once the island is open does not close it.
    override func accessibilityPerformPress() -> Bool {
        guard controller.state.presentation.kind != .expanded else { return false }
        controller.send(.accessibilityPress)
        return true
    }

    var contextMenu: NSMenu?
    /// Shows the menu and returns once it has closed. Tests replace it, since it waits for a person.
    var runContextMenu: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }

    /// Accepts dropped files; returns whether any were kept.
    var onDrop: (([URL]) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.carriesFiles else { return [] }
        controller.send(.dragEntered)
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { controller.model.isDragging && controller.model.takesFiles ? .copy : [] }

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

    // Events from a replaced tracking area are ignored: AppKit gives no order between them
    // and the new area's, and `reconcilePointer` already accounted for the replacement. A foothold can
    // overlap the page, so coming to or leaving one of them does not tell where the pointer is.
    override func mouseEntered(with event: NSEvent) {
        guard !pointerReportsHeld, let id = areaID(of: event) else { return }
        guard target.foothold == nil, let part = pointerLocation.map(part(at:)) else { return reconcilePointer() }
        if part != .outside, stepsAside() { return }
        if part == areaPart(of: event) {
            readHoverRules()
            let point = convert(event.locationInWindow, from: nil)
            deliver(tracker.entered(area: id, on: part, x: point.x, y: point.y, at: event.timestamp))
        } else {
            // A corner of the bubble's square is not the bubble, and a fast pointer has gone on to another part. And
            // after the areas are replaced, AppKit can report the pointer on one of them when it is not: it took the
            // pointer's place in the window underneath for one in this.
            reconcilePointer(moved: true)
        }
        if part != .outside { watchKey() }
    }

    override func mouseExited(with event: NSEvent) {
        guard !pointerReportsHeld, let id = areaID(of: event) else { return }
        guard target.foothold == nil else { return reconcilePointer() }
        deliver(tracker.exited(area: id, from: areaPart(of: event), at: event.timestamp))
    }

    override func mouseMoved(with event: NSEvent) {
        guard !pointerReportsHeld, tracksMoves else { return }
        let point = convert(event.locationInWindow, from: nil)
        let part = part(at: point)
        if part != .outside, stepsAside() { return }
        if part != tracker.part {
            // An enter or exit went missing, or is still to come.
            reconcilePointer(moved: true)
        } else if part != .outside {
            deliver(tracker.moved(x: point.x, y: point.y, at: event.timestamp))
        }
        // Outside the part is a clear corner of a bubble's square, which is no place to rest.
        if part != .outside { watchKey() }
    }

    /// The page buttons' overflow menu. Popping it up here, rather than with a SwiftUI menu,
    /// gives its exact lifetime, which the reducer needs to hold the island open meanwhile.
    func showPageMenu(_ pages: [PageLabel], current: ExpandedPage) {
        guard !pages.isEmpty else { return }
        let target = PageMenuTarget(pages: pages.map(\.page)) { [weak self] page in self?.controller.send(.selectPage(page)) }
        let menu = NSMenu()
        for (index, label) in pages.enumerated() {
            let item = NSMenuItem(title: label.title, action: #selector(PageMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            item.tag = index
            item.image = NSImage(systemSymbolName: label.symbol, accessibilityDescription: nil)
            item.state = label.page == current ? .on : .off
            menu.addItem(item)
        }
        popUp(menu, keeping: target)
    }

    /// Pops up `menu` at the pointer, holding the island open while it tracks. `target` is kept
    /// alive until the menu closes, for menu items that need an Objective-C target.
    func popUp(_ menu: NSMenu, keeping target: AnyObject? = nil) {
        // Out of the SwiftUI button's action, since popping up a menu runs a nested event loop.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !menu.items.isEmpty else { return }
            self.trackMenu {
                let location = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                withExtendedLifetime(target) { _ = menu.popUp(positioning: nil, at: location, in: self) }
            }
        }
    }

    /// Holds the island open around a menu's nested loop. A choice is sent inside `present`.
    private func trackMenu(_ present: () -> Void) {
        presentsMenu = true
        menuTracking(true)
        present()
        menuTracking(false)
        presentsMenu = false
    }

    /// A menu that a view inside the open island shows by itself: a file on the shelf, a text field.
    /// AppKit tells only the view that owns the menu, and that can be any view, so this listens to
    /// every menu and leaves out the ones that belong to another window or to the menu bar.
    @objc private func viewMenuOpened(_ note: Notification) {
        guard !presentsMenu, viewMenu == nil, controller.state.presentation.kind == .expanded,
              let menu = note.object as? NSMenu, menu !== NSApp.mainMenu else { return }
        if let source = menuSource(), source !== window { return }
        viewMenu = menu
        menuTracking(true)
    }

    @objc private func viewMenuClosed(_ note: Notification) {
        guard let viewMenu, note.object as? NSMenu === viewMenu else { return }
        self.viewMenu = nil
        menuTracking(false)
    }

    /// The pointer is reconciled before the close is reported, so a menu that closed away from the
    /// island leaves it open. Keys pass only while the menu tracks.
    private func menuTracking(_ open: Bool) {
        let panel = window as? IslandPanel
        if open {
            panel?.passesKeys = true
            controller.send(.menuTracking(true))
        } else {
            // Where the pointer is first, then that the menu closed: the reducer keeps the island
            // open after a menu closed away from it, and needs the pointer's real position to tell.
            reconcilePointer()
            controller.send(.menuTracking(false))
            panel?.passesKeys = false
        }
    }

    /// Moves stop arriving when the pointer stops, so a timer looks again at the deadline.
    /// One check is pending at a time. If the deadline moved later, it re-arms itself; if it moved sooner, as when
    /// a pointer leaves the top edge, another check takes its place.
    private func scheduleRestCheck() {
        guard let deadline = tracker.deadline, restCheck == nil || deadline < restCheckTime else { return }
        restCheck?.cancel()
        restCheckTime = deadline
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restCheck = nil
                self.deliver(self.tracker.check(at: ProcessInfo.processInfo.systemUptime))
            }
        }
        restCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: item)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The pointer's foothold on screen: too faint to see, and enough for the window server, which gives the
/// pointer to the window that has a pixel under it.
private final class FootholdView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
    }
}

/// Turns a display link's frames into the time since they began. The link keeps it alive.
@MainActor
final class FrameClock: NSObject {
    private let draw: (TimeInterval) -> Void
    private var start: TimeInterval?

    init(_ draw: @escaping (TimeInterval) -> Void) {
        self.draw = draw
    }

    @objc func tick(_ link: CADisplayLink) {
        // The first frame is one frame on from what is on screen, however long the link took to start.
        let start = start ?? link.targetTimestamp - link.duration
        self.start = start
        draw(link.targetTimestamp - start)
    }
}

/// Receives the page menu's choice; menu items need an Objective-C target.
private final class PageMenuTarget: NSObject {
    let pages: [ExpandedPage]
    let onChoose: (ExpandedPage) -> Void

    init(pages: [ExpandedPage], onChoose: @escaping (ExpandedPage) -> Void) {
        self.pages = pages
        self.onChoose = onChoose
    }

    @objc func choose(_ sender: NSMenuItem) {
        if pages.indices.contains(sender.tag) { onChoose(pages[sender.tag]) }
    }
}

/// Supplies the environment the island's views read.
struct IslandEnvironment: View {
    let state: IslandViewState
    let actions: IslandActions
    let artwork: ArtworkProvider
    var companion: CompanionModel? = nil
    let send: (IslandEvent) -> Void

    var body: some View {
        IslandRootView(state: state, send: send)
            .environment(\.islandActions, actions)
            .environment(\.artwork, artwork)
            .environment(\.companion, state.showsCompanion ? companion : nil)
            .environment(\.agenda, state.agenda)
            .environment(\.homeTools, state.homeTools)
            .environment(\.vitals, state.vitals)
            .environment(\.mixer, state.mixer)
            .environment(\.islandPages, state.pages)
            .environment(\.selectedControl, state.selectedControl)
            .environment(\.wantedSize, state.wantedSize)
            .environment(\.shelfSelection, state.shelfSelection)
            .environment(\.islandMotion, state.motion)
            .environment(\.visualizerMode, state.visualizerMode)
            .environment(\.soundListener, state.soundListener)
            .environment(\.islandAccent, state.accent.map { LiltStyle.accent($0) })
            .environment(\.islandOpenSize, state.openSize)
            .environment(\.islandGlows, state.ambientGlow)
            .environment(\.islandPinned, state.isPinned)
            .environment(\.islandKeepAwake, state.isKeepAwakeActive)
            .environment(\.agentDesk, state.agentDesk)
    }
}

/// Turns a two-finger trackpad gesture into swipes, and says how far it has pulled the island on the way to one.
/// Horizontal swipes fire only while closed (`allowHorizontal`), and once per gesture; while open, horizontal
/// motion belongs to `PageSwipe`.
struct SwipeAccumulator {
    /// How far the fingers go before their direction counts, and how far up or down for a swipe, in points.
    private static let slack = 10.0, reach = 40.0

    private var dx = 0.0
    private var dy = 0.0
    private var fired: SwipeDirection?

    /// How far the fingers have pulled down since their direction was clear, or pushed up when negative. 0 once
    /// they have gone far enough for a swipe, and when they went sideways.
    var pull: Double {
        guard abs(dy) > Self.slack, isUpright else { return 0 }
        return dy - (dy > 0 ? Self.slack : -Self.slack)
    }

    private var isUpright: Bool { abs(dy) > abs(dx) * 1.2 }

    mutating func consume(_ event: NSEvent, allowHorizontal: Bool = false) -> SwipeDirection? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began) || event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            self = SwipeAccumulator()
        }
        guard !event.phase.contains(.ended), !event.phase.contains(.cancelled) else { return nil }
        // Normalize to finger movement regardless of the natural scrolling setting.
        let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        dx += event.scrollingDeltaX * sign
        dy += event.scrollingDeltaY * sign
        switch fired {
        // Fingers that did not lift can take it back: they count again from where they turn round.
        case .down where dy > 0, .up where dy < 0, .left, .right: (dx, dy) = (0, 0)
        case .down, .up, nil: break
        }
        if abs(dy) > Self.reach, isUpright {
            fired = dy > 0 ? .down : .up
            (dx, dy) = (0, 0)
            return fired
        }
        // A sideways gesture belongs to the open pages (`Swipe`), and drift in it can't fire a vertical swipe.
        if fired == nil, abs(dx) > Self.reach, abs(dx) > abs(dy) * 1.2 {
            fired = dx < 0 ? .left : .right
            return allowHorizontal ? fired : nil
        }
        return nil
    }
}
