import AppKit
import LiltCore
import QuartzCore
import SwiftUI

/// Drives `PageSwipe` from trackpad scroll events and publishes the live offset.
///
/// A display link runs only while the page is settling back, and the morph layer is asked to
/// step aside only while two pages are on screen. Nothing here is scheduled while the island is still.
@MainActor
final class PageSwipeDriver: NSObject {
    private let controller: IslandController
    private var gesture = PageSwipe()
    private var accumulator = SwipeAccumulator()
    private var owner = Owner.none
    private var anchor: ExpandedPage?
    private var lockedWidth = 0.0
    private var handed: ExpandedPage?
    /// The page change this driver just asked for, so it is not treated as someone else's.
    private var accepted: ExpandedPage?
    private var drawsInline = false
    private var morphQuiet = false
    private var held = false
    private var swallowMomentum = false
    private var generation = 0
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var inlineArm: DispatchWorkItem?
    private var idleClear: DispatchWorkItem?
    private enum Owner { case none, paging, legacy }

    init(controller: IslandController) {
        self.controller = controller
    }

    /// The view whose screen the settle follows. Called once the host exists.
    func attach(_ view: NSView) {
        self.view = view
    }

    /// Work already queued to run later: the inline handoff and the idle clear.
    var pendingWork: Int { (inlineArm == nil ? 0 : 1) + (idleClear == nil ? 0 : 1) }

    /// Drops the display link and any queued handoff. Safe from the view's deinit: it does not
    /// touch the controller. The view is destroyed on the main thread.
    nonisolated func stop() {
        MainActor.assumeIsolated {
            self.cancelScheduled()
            self.generation += 1
            self.link?.invalidate()
            self.link = nil
        }
    }

    func pageChanged(to page: ExpandedPage?) {
        if let accepted, page == accepted {
            self.accepted = nil
            return
        }
        guard inFlight else { return }
        cancel()
    }

    func handle(_ event: NSEvent, pointerInside: Bool) -> NSEvent? {
        if !event.momentumPhase.isEmpty {
            let sideways = swallowMomentum || owner == .paging && (gesture.snapshot.axis == .horizontal || gesture.showsSlide)
            if sideways {
                if event.momentumPhase.contains(.ended) { swallowMomentum = false }
                return nil
            }
            return event
        }
        guard event.hasPreciseScrollingDeltas else { return event }

        let began = event.phase.contains(.began)
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if began {
            swallowMomentum = false
            begin(pointerInside: pointerInside)
        }
        switch owner {
        case .paging:
            let outcome = feed(event)
            // Before the commit renders, so that render does not spring the shape to the new page.
            if gesture.showsSlide { controller.beginSwipeShape() }
            apply(outcome)
            publish()
            armInlineIfNeeded()
            ensureLink()
            if ended {
                let sideways = gesture.snapshot.axis == .horizontal || gesture.showsSlide || abs(gesture.snapshot.offset) > 0.5
                owner = .none
                accumulator.reset()
                if sideways { swallowMomentum = true }
                finishIfIdle()
            }
            syncHold()
            if gesture.snapshot.axis == .horizontal || gesture.showsSlide { return nil }
            return event
        case .legacy:
            if let direction = accumulator.consume(event) { controller.send(.swipe(direction)) }
            if ended { owner = .none }
            return event
        case .none:
            return event
        }
    }

    // MARK: - Gesture

    private var inFlight: Bool {
        owner == .paging || gesture.snapshot.active || gesture.isSettling || drawsInline || morphQuiet
            || held || inlineArm != nil || idleClear != nil || abs(gesture.snapshot.offset) > 0.5
    }

    private func begin(pointerInside: Bool) {
        generation += 1
        cancelScheduled()
        guard pagingAllowed(pointerInside: pointerInside) else {
            owner = .legacy
            return
        }
        owner = .paging
        accumulator.reset()
        if !gesture.isSettling, abs(gesture.snapshot.offset) <= 0.5 {
            anchor = controller.model.expansion.page
            if let anchor { lockedWidth = contentWidth(anchor) }
            handed = nil
        }
    }

    private func pagingAllowed(pointerInside: Bool) -> Bool {
        guard pointerInside, controller.model.behavior.swipeBetweenPages else { return false }
        guard controller.state.presentation.kind == .expanded, !controller.model.isDragging, !controller.model.isSuppressed else { return false }
        guard let page = controller.model.expansion.page, page != .dropZone else { return false }
        return true
    }

    private func feed(_ event: NSEvent) -> PageSwipe.Outcome {
        let sign: Double = event.isDirectionInvertedFromDevice ? 1 : -1
        let phase: PageSwipe.Phase? = if event.phase.contains(.cancelled) {
            .cancelled
        } else if event.phase.contains(.ended) {
            .ended
        } else if event.phase.contains(.began) {
            .began
        } else if event.phase.contains(.changed) {
            .changed
        } else {
            nil
        }
        let sample = PageSwipe.Sample(dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY * sign,
                                      time: event.timestamp, phase: phase)
        return gesture.feed(sample, context())
    }

    private func context() -> PageSwipe.Context {
        let pages = controller.model.pages
        let current = anchor ?? controller.model.expansion.page ?? .home
        let index = pages.firstIndex(of: current) ?? 0
        return PageSwipe.Context(width: lockedWidth > 0 ? lockedWidth : contentWidth(current),
                                 canPrevious: index > 0, canNext: index + 1 < pages.count,
                                 reduceMotion: controller.state.motion.reduceMotion,
                                 spring: controller.state.motion.spring(.content))
    }

    private func contentWidth(_ page: ExpandedPage) -> Double {
        let activity: Activity? = if case .activity(let id) = page { controller.model.activities[id] } else { nil }
        let size = IslandLayout.expandedSize(for: page, activity: activity, notch: controller.state.notch,
                                             openSize: controller.state.openSize)
        let inset = Double(OpenSpacing(controller.state.openSize).horizontal)
        return max(1, size.width - 2 * inset)
    }

    private func apply(_ outcome: PageSwipe.Outcome) {
        switch outcome {
        case .vertical(let direction):
            controller.send(.swipe(direction))
        case .commit(let next):
            if let anchor, let target = neighbour(of: anchor, next: next), target != handed {
                handed = target
                select(target)
            }
        case .arrived, .none:
            break
        }
        if let handed, let anchor, !gesture.snapshot.committed, handed != anchor {
            self.handed = nil
            select(anchor)
        }
    }

    private func neighbour(of anchor: ExpandedPage, next: Bool) -> ExpandedPage? {
        let pages = controller.model.pages
        guard let index = pages.firstIndex(of: anchor) else { return nil }
        let target = index + (next ? 1 : -1)
        guard pages.indices.contains(target) else { return nil }
        return pages[target]
    }

    private func select(_ page: ExpandedPage) {
        accepted = page
        controller.send(.selectPage(page))
        accepted = nil
    }

    // MARK: - What the view draws

    private func publish() {
        var reading = PageSwipeReading()
        let snap = gesture.snapshot
        let sliding = anchor != nil && lockedWidth > 1
            && (gesture.showsSlide || abs(snap.offset) > 0.5)
        // Quiet before the pair is inserted, so the neighbour appears in place instead of fading in.
        if sliding { morphQuiet = true }
        reading.active = snap.active
        reading.axis = snap.axis
        reading.offset = snap.offset
        reading.committed = snap.committed
        reading.anchor = anchor
        reading.width = lockedWidth
        reading.drawsInline = drawsInline
        reading.morphQuiet = morphQuiet
        reading.sliding = sliding
        if sliding, let anchor {
            let neighbor = revealed(offset: snap.offset)
            if let neighbor { reading.neighborWidth = contentWidth(neighbor) }
            let shape = swipeShape(anchor: anchor, neighbor: neighbor, offset: snap.offset)
            reading.islandWidth = shape.width
            reading.islandHeight = shape.height
            controller.updateSwipeShape(shape)
        } else if controller.pageSwipeDrivesShape {
            controller.endSwipeShape()
        }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { controller.state.pageSwipe = reading }
    }

    /// The neighbour the offset has pulled on screen, if the anchor has one that way.
    private func revealed(offset: Double) -> ExpandedPage? {
        guard let anchor else { return nil }
        if offset < -0.5 { return neighbour(of: anchor, next: true) }
        if offset > 0.5 { return neighbour(of: anchor, next: false) }
        return nil
    }

    /// Island size for this offset. No neighbour, or not yet a visible one, stays on the anchor.
    /// At either end the size is that page's real size, so the handoff does not move a pixel.
    private func swipeShape(anchor: ExpandedPage, neighbor: ExpandedPage?, offset: Double) -> IslandGeometry {
        let from = pageGeometry(anchor)
        guard let neighbor, abs(offset) > 0.5, lockedWidth > 1 else { return from }
        let span = min(1, abs(offset) / lockedWidth)
        if span >= 1 { return pageGeometry(neighbor) }
        let to = pageGeometry(neighbor)
        return IslandGeometry(width: from.width + (to.width - from.width) * span,
                              height: from.height + (to.height - from.height) * span,
                              topRadius: from.topRadius, bottomRadius: from.bottomRadius,
                              shadow: from.shadow, opacity: from.opacity)
    }

    private func pageGeometry(_ page: ExpandedPage) -> IslandGeometry {
        let activity: Activity? = if case .activity(let id) = page { controller.model.activities[id] } else { nil }
        return controller.layout.geometry(for: .expanded(page: page, activity: activity))
    }

    /// One frame with a quiet morph layer, then the pages draw their own elements and slide.
    private func armInlineIfNeeded() {
        let moving = gesture.showsSlide || (abs(gesture.snapshot.offset) > 0.5 && (gesture.snapshot.active || gesture.isSettling))
        guard moving else { return }
        if !morphQuiet {
            morphQuiet = true
            publish()
        }
        guard !drawsInline, inlineArm == nil else { return }
        let generation = generation
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inlineArm = nil
                guard generation == self.generation else { return }
                guard self.gesture.showsSlide || abs(self.gesture.snapshot.offset) > 0.5 else { return }
                self.drawsInline = true
                self.publish()
            }
        }
        inlineArm = item
        DispatchQueue.main.async(execute: item)
    }

    private func ensureLink() {
        guard gesture.isSettling else {
            link?.invalidate()
            link = nil
            return
        }
        guard link == nil, let view else { return }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc nonisolated private func tick(_ link: CADisplayLink) {
        let time = link.timestamp
        MainActor.assumeIsolated {
            let outcome = self.gesture.advance(to: time)
            self.publish()
            guard outcome == .arrived else { return }
            self.link?.invalidate()
            self.link = nil
            self.finishIfIdle()
        }
    }

    private func finishIfIdle() {
        guard !gesture.snapshot.active, !gesture.isSettling else { return }
        let leftover = drawsInline || morphQuiet || gesture.snapshot.committed || gesture.snapshot.axis != .none
            || abs(gesture.snapshot.offset) > 0.5
        guard leftover else { return }
        scheduleIdleClear()
    }

    private func scheduleIdleClear() {
        guard idleClear == nil else { return }
        let generation = generation
        let wasInline = drawsInline
        let delay: TimeInterval
        if !wasInline, gesture.snapshot.committed, controller.state.motion.reduceMotion {
            let swap = controller.state.motion.pageSwap
            delay = swap.exit + swap.enterDelay + swap.enter
        } else {
            delay = 0
        }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleClear = nil
                guard generation == self.generation else { return }
                guard !self.gesture.snapshot.active, !self.gesture.isSettling else { return }
                if wasInline && self.drawsInline {
                    self.drawsInline = false
                    self.morphQuiet = true
                    self.clearGesture()
                    self.publish()
                    self.syncHold()
                    self.scheduleIdleClear()
                    return
                }
                self.drawsInline = false
                self.morphQuiet = false
                self.clearGesture()
                self.publish()
                self.syncHold()
            }
        }
        idleClear = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func clearGesture() {
        gesture.rest()
        anchor = nil
        lockedWidth = 0
        handed = nil
    }

    private func syncHold() {
        let want = owner == .paging || gesture.snapshot.active || gesture.isSettling
        guard want != held else { return }
        held = want
        controller.send(.pageSwipeHold(want))
    }

    private func cancel() {
        generation += 1
        cancelScheduled()
        link?.invalidate()
        link = nil
        owner = .none
        swallowMomentum = false
        accumulator.reset()
        drawsInline = false
        morphQuiet = false
        clearGesture()
        // The render that noticed the foreign page change is still going, and it has to spring
        // the shape itself. Leaving the flag set would make that render skip the shape.
        controller.pageSwipeDrivesShape = false
        publish()
        syncHold()
    }

    private func cancelScheduled() {
        inlineArm?.cancel()
        inlineArm = nil
        idleClear?.cancel()
        idleClear = nil
    }
}
