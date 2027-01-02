import AppKit
import LiltCore
import SwiftUI

/// The pieces: activities pulled out of the island, each in a small window of its own (`PieceMotion` moves it).
///
/// The island's model says which activities float, so an activity is always in one place. This class has a window for
/// each of them, follows the hand, and keeps where they rest. While nothing floats and nothing is pulled it has no
/// window, no timer and no monitor. At rest a piece has no display link.
@MainActor
final class PieceController {
    /// The displays, with y going down from the top of the first one.
    struct Desk {
        var rooms: [PieceRoom]
        /// The display with the island.
        var home: String
        /// The top of the first display, from where y is counted.
        var top: Double

        func down(_ point: NSPoint) -> CGPoint { CGPoint(x: point.x, y: top - point.y) }
    }

    private let controller: IslandController
    private let actions: IslandActions
    private let artwork: ArtworkProvider
    private let defaults: UserDefaults
    private static let key = "pieces"

    private(set) var pieces: [Piece] = []
    private var fading: [Piece] = []
    private var book: PieceBook {
        didSet { if book != oldValue { defaults.set(book.data, forKey: Self.key) } }
    }
    /// Where a piece was before it went back into the notch, until Lilt quits.
    private var past: [String: PieceBook.Entry] = [:]

    /// The island's window. Nil while no display has one.
    var islandFrame: () -> NSRect? = { nil }
    /// Tests replace what follows.
    var desk: () -> Desk = { .current }
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    var buttons: () -> Int = { NSEvent.pressedMouseButtons }
    /// Calls back before each frame the view's display draws, with the seconds since the last, until what it returns is called.
    var everyFrame: (_ view: NSView, _ draw: @escaping (TimeInterval) -> Void) -> () -> Void = { view, draw in
        var last = 0.0
        let frames = FrameClock { draw($0 - last); last = $0 }
        /// A drag must keep following the hand even while a fullscreen app hides the window.
        let tick = #selector(FrameClock.tick(_:))
        let link = view.window?.screen?.displayLink(target: frames, selector: tick) ?? view.displayLink(target: frames, selector: tick)
        link.preferredFrameRateRange = FramePace.glide.range()
        link.add(to: .main, forMode: .common)
        return { link.invalidate() }
    }
    var after: (_ delay: TimeInterval, _ work: DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }

    /// The songs' lines and rings, which a low battery does without.
    var showsProgress = true {
        didSet { for piece in pieces where piece.state.showsProgress != showsProgress { piece.state.showsProgress = showsProgress } }
    }

    init(controller: IslandController, actions: IslandActions, artwork: ArtworkProvider, defaults: UserDefaults = .standard) {
        self.controller = controller
        self.actions = actions
        self.artwork = artwork
        self.defaults = defaults
        book = PieceBook(data: defaults.data(forKey: Self.key))
        controller.pieceOfferedSince = { [weak self] id in self?.offeredSince(id) }
        // So that the first thing they tell is told by a piece. A timer is known only once it is there (`sync`).
        for entry in book.entries where Activity.standing.contains(ActivityID(entry.key)) { controller.send(.float(ActivityID(entry.key))) }
    }

    private var motion: MotionSystem { controller.state.motion }

    /// The lower edge of what the island shows, or nil while it is not there.
    private func edge(on desk: Desk) -> NotchEdge? {
        guard !controller.model.isSuppressed, let frame = islandFrame(), let room = desk.rooms.first(where: { $0.display == desk.home }) else { return nil }
        let shape = controller.layout.restingGeometry(for: controller.model)
        let half = shape.width / 2 - min(shape.bottomRadius, shape.width / 4)
        return NotchEdge(left: frame.midX - half, right: frame.midX + half, y: desk.top - frame.maxY + shape.height, display: room.bounds)
    }

    // MARK: - Out of the notch

    /// A press on the island that may become a pull.
    private struct Press {
        let id: ActivityID
        let start: NSPoint
        /// What the press does as a click. It opened the island already, and opens it again if nothing came of the pull.
        let click: IslandEvent?
    }
    private var press: Press?
    private var pressMonitor: Any?
    /// A click whose hand slips does not go this far.
    private static let slip = 9.0
    /// A pull let go of this early was a click after all.
    private static let clickReach = 26.0

    /// The mouse went down on an activity in the island. `click` is what that did, if it opened the island.
    func pressed(_ id: ActivityID, click: IslandEvent?) {
        pressEnded()
        guard controller.model.activities[id]?.canFloat == true else { return }
        press = Press(id: id, start: mouse(), click: click)
        // Another press ends it too: the mouse-up is lost when the island gives the keyboard back at that moment.
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown]) { [weak self] event in
            if event.type == .leftMouseDragged { self?.pressMoved() } else { self?.pressEnded() }
            return event
        }
    }

    func pressEnded() {
        press = nil
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        pressMonitor = nil
    }

    func pressMoved() {
        guard let press else { return }
        let now = mouse(), x = now.x - press.start.x, y = press.start.y - now.y
        guard hypot(x, y) > Self.slip else { return }
        pressEnded()
        // Up is out of the display, and a way to say never mind.
        guard y > -abs(x), let activity = controller.model.activities[press.id], activity.canFloat, !controller.model.activities.loose.contains(press.id) else { return }
        let desk = desk()
        release(press.id)
        // From the edge that the notch has without it.
        let edge = edge(on: desk) ?? .nowhere
        let piece = make(activity, PieceMotion(pulledAt: desk.down(press.start), from: edge, motion: motion))
        piece.click = press.click
        piece.grabbedAt = desk.down(press.start)
        piece.state.isLoose = motion.reduceMotion
        piece.state.isShown = !motion.reduceMotion
        piece.state.scale = piece.motion.scale
        show(piece)
        run(piece)
        reveal(piece)
    }

    /// Takes the activity out of the island. Its piece is made right after that, and not by `sync`.
    private func release(_ id: ActivityID) {
        released = id
        controller.send(.float(id))
        released = nil
    }
    private var released: ActivityID?

    /// Lets an activity float without a hand: it flies out of the notch to where it was last, or to the lower right corner.
    func float(_ id: ActivityID) {
        guard let activity = controller.model.activities[id], activity.canFloat, !controller.model.activities.loose.contains(id) else { return }
        let desk = desk(), place = past[Self.kind(activity)]?.place ?? PiecePlace(display: desk.home, x: 1, y: 1)
        guard let room = desk.rooms.first(where: { $0.display == place.display }) ?? desk.rooms.first(where: { $0.display == desk.home }) ?? desk.rooms.first else { return }
        release(id)
        let start = edge(on: desk) ?? .nowhere
        let piece: Piece
        if motion.reduceMotion || start == .nowhere {
            piece = make(activity, PieceMotion(restingAt: room.center(of: place), near: start, motion: motion))
            piece.state.isShown = false
        } else {
            piece = make(activity, PieceMotion(pulledAt: CGPoint(x: (start.left + start.right) / 2, y: start.y - 4), from: start, motion: motion))
            piece.state.scale = piece.motion.scale
        }
        show(piece)
        controller.feedback(.pin)
        rest(piece, at: place)
        if !piece.isMoving, piece.pendingPlacement == nil { settled(piece) }
    }

    /// Everything that floats goes back into the notch.
    func dockAll() {
        for piece in pieces { goHome(piece) }
    }

    /// One activity takes the place of another, as a break takes that of the focus block before it. False if that one does not float.
    func pass(to new: ActivityID, from entry: PieceBook.Entry?) -> Bool {
        guard var entry, let activity = controller.model.activities[new] else { return false }
        entry.key = PieceBook.key(activity)
        book[entry.key] = entry
        sync(controller.model)
        return true
    }

    /// What is kept about an activity that floats.
    func entry(of id: ActivityID) -> PieceBook.Entry? {
        pieces.first { $0.id == id && !$0.isGoingHome }.flatMap { book[PieceBook.key($0.state.activity)] }
    }

    // MARK: - What the island holds

    /// Follows the island after each of its events.
    func sync(_ model: IslandModel) {
        for piece in fading {
            piece.capture.update(model.behavior.captureHiding, isPrivate: piece.state.activity.isPrivate, motion: motion, after: after)
        }
        guard !pieces.isEmpty || !book.entries.isEmpty || !model.activities.loose.isEmpty else { return }
        let live = model.activities.ranked
        // What floated before Lilt was started again, or before it ended, does so again.
        for activity in live where activity.canFloat && !model.activities.loose.contains(activity.id) && book[PieceBook.key(activity)] != nil {
            if model.peek == activity.id { cutShort = activity.id }
            controller.send(.float(activity.id))
        }
        for piece in pieces {
            guard let activity = model.activities[piece.id] else {
                end(piece)
                continue
            }
            piece.capture.update(model.behavior.captureHiding, isPrivate: activity.isPrivate, motion: motion, after: after) {
                update(piece, with: activity)
            }
        }
        for activity in live where model.activities.loose.contains(activity.id) && activity.id != released && !pieces.contains(where: { $0.id == activity.id }) {
            restore(activity)
        }
        setHidden(model)
    }

    /// Its news had begun to show in the island when it was found to float, and its piece shows them instead.
    private var cutShort: ActivityID?

    /// An activity that floats has news.
    func alert(_ id: ActivityID, _ kind: HapticKind?) {
        // The news comes before the island tells of its change, and may be the first of an activity that floated before.
        sync(controller.model)
        guard let piece = pieces.first(where: { $0.id == id }), let activity = controller.model.activities[id] else { return }
        // The news is of something else, and what it asks was put away.
        if let asks = activity.content.asks, let seen = piece.seen, seen.asks == asks, seen.waiting >= activity.content.waiting { return }
        if let kind, !piece.isHidden { controller.feedback(kind) }
        // An agent asks: there is room for all of it at once, as in the island.
        if activity.content.asks != nil { piece.isAsked = true }
        look(at: piece, for: controller.model.behavior.peekDuration)
    }

    private func update(_ piece: Piece, with activity: Activity) {
        let old = piece.state.activity
        guard old != activity else { return }
        if old.content.asks != activity.content.asks {
            // A press meant for what was there before must not answer this.
            piece.offeredSince = controller.uptime()
            if activity.content.asks == nil { piece.isAsked = false }
        }
        // One that was answered leaves room for the next to be new.
        if let seen = piece.seen { piece.seen?.waiting = min(seen.waiting, activity.content.waiting) }
        let page = ExpandedPage.activity(activity.id)
        let change = { piece.state.activity = activity }
        if Presentation.expanded(page: page, activity: activity).needsContentAnimation(from: .expanded(page: page, activity: old)) {
            withAnimation(controller.state.animation(.shift), change)
        } else {
            change()
        }
        reform(piece)
    }

    private func restore(_ activity: Activity) {
        let desk = desk()
        let entry = book[PieceBook.key(activity)] ?? PieceBook.Entry(key: PieceBook.key(activity), place: PiecePlace(display: desk.home, x: 1, y: 1), form: .card)
        let piece = make(activity, PieceMotion(restingAt: .zero, near: .nowhere, motion: motion))
        piece.form = entry.form
        piece.place = entry.place
        piece.state.isShown = false
        reform(piece, animated: false)
        // It fades in where it belongs, and does not come flying.
        if let center = centers(on: desk)[ObjectIdentifier(piece)] { piece.motion = PieceMotion(restingAt: center, near: .nowhere, motion: motion) }
        place(piece, on: desk)
        show(piece)
        settled(piece)
        arrange()
        if cutShort == activity.id {
            cutShort = nil
            look(at: piece, for: controller.model.behavior.peekDuration)
        }
    }

    /// The activity is over. One that there is only one of keeps its place for the next time.
    private func end(_ piece: Piece) {
        if piece.isGoingHome { return dock(piece, isSilent: true) }
        if !Activity.standing.contains(piece.id) { book[PieceBook.key(piece.state.activity)] = nil }
        remove(piece, fades: true)
        arrange()
    }

    private func remove(_ piece: Piece, fades: Bool) {
        piece.stopFrames?()
        piece.stopFrames = nil
        piece.waiting?.cancel()
        piece.pendingPlacement = nil
        pieces.removeAll { $0 === piece }
        // It may have been over another one.
        renewOffers()
        piece.neckPanel?.orderOut(nil)
        guard fades else { return piece.panel.orderOut(nil) }
        withAnimation(.easeOut(duration: 0.16)) { piece.state.isShown = false }
        fading.append(piece)
        after(0.2, DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                piece.panel.orderOut(nil)
                self?.fading.removeAll { $0 === piece }
            }
        })
    }

    /// Hide Island and a sleeping Mac hide them too, and a full-screen app those on its display.
    private func setHidden(_ model: IslandModel) {
        let desk = desk()
        for piece in pieces { setHidden(piece, on: desk, at: piece.motion.center, model: model) }
        renewOffers()
    }

    private func setHidden(_ piece: Piece, on desk: Desk, at center: CGPoint, model: IslandModel) {
        let hidden = !model.suppressions.isDisjoint(with: [.userHidden, .asleep])
            || model.suppressions.contains(.fullscreen) && desk.room(at: center)?.display == desk.home
        guard hidden != piece.isHidden else { return }
        piece.isHidden = hidden
        if hidden {
            piece.panel.orderOut(nil)
            piece.neckPanel?.orderOut(nil)
            piece.neckPanel = nil
        } else {
            if piece.state.activity.asksSomething { piece.offeredSince = controller.uptime() }
            piece.panel.orderFrontRegardless()
            piece.host.pointerMayHaveMoved()
        }
    }

    // MARK: - In the hand

    /// The hand moves a piece that it pressed at `point`.
    fileprivate func grab(_ piece: Piece, at point: NSPoint) {
        guard pieces.contains(where: { $0 === piece }) else { return }
        let desk = desk()
        piece.pendingPlacement = nil
        if piece.isGoingHome {
            piece.isGoingHome = false
            save(piece)
        }
        if !piece.state.isShown { piece.state.isShown = true }
        piece.grabbedAt = desk.down(point)
        piece.click = nil
        piece.reach = PieceMotion.breakLength
        piece.motion.motion = motion
        piece.motion.notchMoved(to: edge(on: desk) ?? .nowhere)
        piece.motion.grab(at: desk.down(point))
        piece.host.pointerMayHaveMoved()
        lift(piece)
        tied(piece)
        run(piece)
    }

    private func letGo(_ piece: Piece) {
        let desk = desk(), edge = edge(on: desk)
        let center = piece.motion.center + piece.state.offset
        switch PieceLanding(center: center, hand: desk.down(mouse()), shape: piece.state.shape, velocity: piece.motion.throwVelocity,
                            isTied: piece.motion.state == .tied, edge: edge, rooms: desk.rooms) {
        case .place(let place): rest(piece, at: place)
        case .notch where piece.reach < Self.clickReach:
            dock(piece, isSilent: true)
            if let click = piece.click { controller.send(click) }
        case .notch, nil: goHome(piece)
        }
    }

    /// It rests there from now on.
    private func rest(_ piece: Piece, at place: PiecePlace) {
        piece.place = place
        piece.isJustPut = true
        save(piece)
        // Out of the hand first. Where it goes is decided among all that rest.
        piece.motion.place(at: piece.motion.center)
        tied(piece)
        arrange()
        piece.host.pointerMayHaveMoved()
    }

    private func save(_ piece: Piece) {
        guard !piece.isGoingHome, let place = piece.place else { return }
        let entry = PieceBook.Entry(key: PieceBook.key(piece.state.activity), place: place, form: piece.form)
        book[entry.key] = entry
        past[Self.kind(piece.state.activity)] = entry
    }

    private static func kind(_ activity: Activity) -> String {
        if case .timer = activity.content { "timer" } else { activity.id.rawValue }
    }

    /// With Reduce Motion a piece goes out where it is and comes up where it belongs.
    private func jump(_ piece: Piece) {
        guard case .placed(let center) = piece.motion.state else { return }
        piece.stopFrames?()
        piece.stopFrames = nil
        if !piece.state.isShown || distance(center, windowCenter(piece)) <= 1 {
            return finishJump(piece, at: center)
        }
        withAnimation(.easeOut(duration: 0.1)) { piece.state.isShown = false }
        let work = DispatchWorkItem { [weak self, weak piece] in
            MainActor.assumeIsolated {
                guard let piece else { return }
                self?.finishJump(piece, at: center)
            }
        }
        piece.pendingPlacement = work
        after(0.12, work)
    }

    private func finishJump(_ piece: Piece, at center: CGPoint) {
        piece.pendingPlacement = nil
        piece.motion = PieceMotion(restingAt: center, near: .nowhere, motion: motion)
        place(piece, on: desk())
        settled(piece)
    }

    fileprivate func goHome(_ piece: Piece) {
        guard !piece.isGoingHome else { return }
        guard !motion.reduceMotion, !piece.isHidden, let edge = edge(on: desk()) else { return dock(piece, fades: true) }
        book[PieceBook.key(piece.state.activity)] = nil
        piece.isGoingHome = true
        piece.reveals = nil
        piece.isAsked = false
        piece.motion.motion = motion
        piece.motion.notchMoved(to: edge)
        lift(piece)
        piece.motion.sendHome()
        tied(piece)
        run(piece)
        // A display that draws no frames must not keep it out here.
        let limit = DispatchWorkItem { [weak self, weak piece] in
            MainActor.assumeIsolated { if let piece { self?.dock(piece) } }
        }
        piece.pendingPlacement = limit
        after(1.5, limit)
    }

    /// The notch has it.
    private func dock(_ piece: Piece, fades: Bool = false, isSilent: Bool = false) {
        guard pieces.contains(where: { $0 === piece }) else { return }
        piece.isGoingHome = false
        book[PieceBook.key(piece.state.activity)] = nil
        remove(piece, fades: fades)
        if !isSilent { controller.feedback(.drop) }
        controller.send(.dock(piece.id))
        arrange()
    }

    // MARK: - Frames

    private func run(_ piece: Piece) {
        piece.wasReadable = false
        guard piece.stopFrames == nil else { return }
        piece.stopFrames = everyFrame(piece.host) { [weak self, weak piece] time in
            if let piece { self?.advance(piece, by: time) }
        }
    }

    private func advance(_ piece: Piece, by time: TimeInterval) {
        guard pieces.contains(where: { $0 === piece }) else { return }
        let desk = desk()
        if piece.motion.isInHand {
            let hand = desk.down(mouse())
            piece.motion.move(to: hand)
            piece.reach = max(piece.reach, distance(hand, piece.grabbedAt))
        }
        if piece.motion.isInHand || piece.isGoingHome { piece.motion.notchMoved(to: edge(on: desk) ?? .nowhere) }
        switch piece.motion.advance(by: time) {
        case .parted:
            // It pops into the form it had, under the hand.
            controller.feedback(.pin)
            tied(piece)
            reveal(piece)
        case .joined:
            controller.feedback(.levelEdge, isSilent: true)
            piece.motion.shortenGrip(to: PieceMotion.dropRadius * 0.6)
            tied(piece)
        case nil: break
        }
        if piece.motion.isInHand, buttons() & 1 == 0 { letGo(piece) }
        guard pieces.contains(where: { $0 === piece }), piece.isMoving else { return }
        place(piece, on: desk)
        if piece.motion.isSwallowed { return dock(piece) }
        if piece.motion.isSettled { settled(piece) }
    }

    private func settled(_ piece: Piece) {
        piece.stopFrames?()
        piece.stopFrames = nil
        piece.neckPanel?.orderOut(nil)
        piece.neckPanel = nil
        // Under menus, the Dock and the menu bar, over windows.
        piece.panel.level = .floating
        reveal(piece)
        renewOffers()
        piece.host.pointerMayHaveMoved()
    }

    /// Puts the window, the drop and the neck where the motion has them.
    private func place(_ piece: Piece, on desk: Desk) {
        // With Reduce Motion it is whole and follows the hand, with no neck.
        let isCalm = motion.reduceMotion
        let center = isCalm && piece.motion.isInHand ? piece.motion.heldCenter : piece.motion.center
        let size = piece.panel.frame.size
        piece.panel.setFrameOrigin(NSPoint(x: center.x - size.width / 2, y: desk.top - center.y - size.height / 2))
        setHidden(piece, on: desk, at: center, model: controller.model)
        let scale = isCalm ? 1 : piece.motion.scale
        if piece.state.scale != scale { piece.state.scale = scale }
        guard !isCalm, !piece.isHidden else { return }
        let neck = piece.motion.neck, edge = piece.motion.edge
        piece.host.draw(tail: neck.tail(from: edge, at: piece.motion.center, radius: piece.motion.radius), around: piece.motion.center)
        guard let outline = neck.outline(from: edge, to: piece.motion.center, radius: piece.motion.radius, stretch: piece.motion.stretch) else {
            piece.neckPanel?.draw(nil, top: desk.top)
            return
        }
        let panel = piece.neckPanel ?? NeckPanel()
        // From the edge down to where a neck can reach, and a little more than the notch on either side.
        let area = CGRect(x: edge.left - 260, y: edge.y - 2, width: edge.right - edge.left + 520, height: 420)
        panel.setFrame(NSRect(x: area.minX, y: desk.top - area.maxY, width: area.width, height: area.height), display: false)
        panel.draw(outline, top: desk.top)
        if piece.neckPanel == nil {
            piece.neckPanel = panel
            panel.hideFromCapture(piece.capture.isHidden)
            panel.orderFrontRegardless()
        }
    }

    // MARK: - Forms

    /// Gives the piece the next form, and it keeps that.
    func resize(_ piece: Piece) { setForm(piece, piece.state.next) }

    func setForm(_ piece: Piece, _ form: PieceForm) {
        guard piece.state.activity.pieceForms.contains(form) else { return }
        piece.form = form
        piece.reveals = nil
        // What it asks can still be read here again, and in the island.
        piece.isAsked = false
        let content = piece.state.activity.content
        piece.seen = content.asks.map { ($0, content.waiting) }
        save(piece)
        reform(piece)
    }

    /// Opens an agent's piece where all of its request is to be read.
    private func read(_ piece: Piece) {
        piece.isAsked = true
        reform(piece)
    }

    /// Opens a piece that is smaller than that for a while.
    private func look(at piece: Piece, as form: PieceForm = .card, for time: TimeInterval) {
        piece.reveals = max(form, piece.reveals ?? .drop)
        reform(piece)
        close(piece, after: time)
    }

    /// The keys of its page, which the island does not have while it floats: the piece opens to its full size for a while,
    /// or closes again. False if it does not float.
    func show(_ id: ActivityID) -> Bool {
        guard let piece = pieces.first(where: { $0.id == id && !$0.isGoingHome }) else { return false }
        if piece.reveals == .full {
            piece.reveals = nil
            reform(piece)
            close(piece, after: 0)
        } else {
            look(at: piece, as: .full, for: 8)
        }
        controller.feedback(.poke, isSilent: true)
        return true
    }

    private func close(_ piece: Piece, after time: TimeInterval) {
        piece.waiting?.cancel()
        piece.waiting = nil
        guard piece.reveals != nil else { return }
        let work = DispatchWorkItem { [weak self, weak piece] in
            MainActor.assumeIsolated {
                piece?.waiting = nil
                guard let self, let piece, !piece.state.isUnderPointer, !piece.motion.isInHand else { return }
                piece.reveals = nil
                self.reform(piece)
            }
        }
        piece.waiting = work
        after(time, work)
    }

    /// The pointer came onto the piece or left it.
    fileprivate func pointer(_ piece: Piece, isInside: Bool) {
        if !isInside { piece.isJustPut = false }
        let isUnder = isInside && !piece.motion.isInHand && !piece.isGoingHome
        let behavior = controller.model.behavior
        guard isUnder != piece.state.isUnderPointer else {
            // It was let go of while it was open under the hand.
            if !isInside, piece.waiting == nil { close(piece, after: behavior.collapseDelay) }
            return
        }
        piece.state.isUnderPointer = isUnder
        guard isUnder else { return close(piece, after: behavior.collapseDelay) }
        piece.waiting?.cancel()
        piece.waiting = nil
        // The pointer that put it there is on it, and did not ask for more. Its buttons show all the same.
        guard behavior.expandOnHover, piece.state.form == .drop, !piece.isJustPut else { return }
        let work = DispatchWorkItem { [weak self, weak piece] in
            MainActor.assumeIsolated {
                piece?.waiting = nil
                if let piece, piece.state.isUnderPointer { self?.open(piece) }
            }
        }
        piece.waiting = work
        after(behavior.hoverDelay, work)
    }

    private func open(_ piece: Piece) {
        guard piece.state.form == .drop else { return }
        piece.reveals = .card
        reform(piece)
        controller.feedback(.poke, isSilent: true)
    }

    fileprivate func clicked(_ piece: Piece, times: Int) {
        if times == 2 { return resize(piece) }
        piece.isJustPut = false
        pointer(piece, isInside: true)
        open(piece)
    }

    /// Whether a neck holds it, or it is on its way into the notch, and what follows from that.
    private func tied(_ piece: Piece) {
        let isLoose = motion.reduceMotion || piece.motion.state != .tied && !piece.isGoingHome
        if piece.state.isLoose != isLoose { withAnimation(.easeOut(duration: 0.16)) { piece.state.isLoose = isLoose } }
        reform(piece)
    }

    /// Shows the piece in the form it is to have now.
    private func reform(_ piece: Piece, animated: Bool = true) {
        let state = piece.state, forms = state.activity.pieceForms
        var form = piece.motion.state == .tied || piece.isGoingHome ? .drop : max(piece.form, piece.isAsked ? .full : piece.reveals ?? .drop)
        if !forms.contains(form) { form = forms.last ?? .card }
        let index = forms.firstIndex(of: piece.form) ?? 0
        let next = piece.isAsked && piece.form < form ? piece.form : forms[(index + 1) % forms.count]
        if state.next != next { state.next = next }
        let shape = state.activity.pieceShape(form), away = piece.place?.offset(of: shape) ?? .zero
        let offset = CGSize(width: away.x, height: away.y)
        guard form != state.form || offset != state.offset else { return }
        // Its answers come up now, perhaps under a finger that is about to press something else.
        if form != state.form, state.activity.asksSomething { piece.offeredSince = controller.uptime() }
        let change = { state.form = form; state.offset = offset }
        if animated { withAnimation(controller.state.animation(form > state.form ? .open : .shift), change) } else { change() }
        piece.host.setArea(NSRect(x: offset.width - shape.width / 2, y: -offset.height - shape.height / 2, width: shape.width, height: shape.height), radius: shape.radius)
        if animated, piece.place != nil, !piece.motion.isInHand, !piece.isGoingHome { arrange() }
    }

    // MARK: - Places

    /// When the answers of a piece came within reach, or nil while they are not.
    private func offeredSince(_ id: ActivityID) -> TimeInterval? {
        guard let piece = pieces.first(where: { $0.id == id }), isReadable(piece) else { return nil }
        return piece.offeredSince
    }

    /// A request that came to rest, or out from under another piece, can be answered half a second later and not at once.
    private func renewOffers() {
        for piece in pieces where piece.state.activity.asksSomething {
            let isReadable = isReadable(piece)
            if isReadable, !piece.wasReadable { piece.offeredSince = controller.uptime() }
            piece.wasReadable = isReadable
        }
    }

    /// An answer is safe to press only while the whole request rests in view.
    private func isReadable(_ piece: Piece) -> Bool {
        guard piece.state.form == .full, piece.state.isShown, !piece.isHidden, piece.motion.isSettled else { return false }
        let desk = desk()
        func frame(_ piece: Piece) -> CGRect {
            let panel = piece.panel.frame, shape = piece.state.shape
            let center = desk.down(NSPoint(x: panel.midX, y: panel.midY)) + piece.state.offset
            return CGRect(x: center.x - shape.width / 2, y: center.y - shape.height / 2, width: shape.width, height: shape.height)
        }
        let request = frame(piece)
        // Windows rest on whole pixels, so an edge can be a hair over.
        return desk.rooms.contains { $0.frame.insetBy(dx: -1, dy: -1).contains(request) }
            && !pieces.contains { $0 !== piece && !$0.isHidden && frame($0).insetBy(dx: 1, dy: 1).intersects(request) }
    }

    /// Where the drops of all that rest are to be.
    private func centers(on desk: Desk) -> [ObjectIdentifier: CGPoint] {
        let resting = pieces.filter { $0.place != nil && !$0.motion.isInHand && !$0.isGoingHome }
        let centers = PieceStack.centers(resting.map { ($0.place!, $0.state.shape) }, in: desk.rooms, home: desk.home)
        return Dictionary(uniqueKeysWithValues: zip(resting.map(ObjectIdentifier.init), centers))
    }

    /// Sends the pieces to their places, which change with the displays, the Dock and each other.
    private func arrange() {
        let centers = centers(on: desk())
        for piece in pieces {
            guard let center = centers[ObjectIdentifier(piece)], piece.motion.state != .placed(center) else { continue }
            piece.motion.motion = motion
            piece.motion.place(at: center)
            if motion.reduceMotion { jump(piece) } else { run(piece) }
        }
    }

    /// The displays or the Dock changed.
    func screensChanged() {
        guard !pieces.isEmpty else { return }
        arrange()
        setHidden(controller.model)
    }

    // MARK: - Windows

    private func make(_ activity: Activity, _ motion: PieceMotion) -> Piece {
        let state = PieceState(activity: activity)
        state.showsProgress = showsProgress
        let piece = Piece(activity: activity, state: state, motion: motion)
        if let last = past[Self.kind(activity)] { piece.form = last.form }
        let commands = PieceCommands(resize: { [weak self, weak piece] in if let piece { self?.resize(piece) } },
                                     goHome: { [weak self, weak piece] in if let piece { self?.goHome(piece) } },
                                     read: { [weak self, weak piece] in if let piece { self?.read(piece) } },
                                     answersChanged: { [weak controller, weak piece] in if let controller { piece?.offeredSince = controller.uptime() } })
        // A form opens away from the corner it is in, so there is room for the largest one in every direction.
        let shapes = activity.pieceForms.map(activity.pieceShape), shadow = 40.0
        let size = NSSize(width: 2 * ((shapes.map(\.width).max() ?? 0) - PieceMotion.dropRadius + shadow),
                          height: 2 * ((shapes.map(\.height).max() ?? 0) - PieceMotion.dropRadius + shadow))
        let view = PieceView(piece: state, island: controller.state, actions: actions, artwork: artwork, commands: commands)
        piece.host = PieceHostView(view: AnyView(view), piece: piece, controller: self)
        piece.panel = PiecePanel(size: size, content: piece.host)
        piece.capture.apply = { [weak piece] hidden in
            piece?.panel.hideFromCapture(hidden)
            piece?.neckPanel?.hideFromCapture(hidden)
        }
        piece.capture.update(controller.model.behavior.captureHiding, isPrivate: activity.isPrivate, motion: self.motion, after: after)
        pieces.append(piece)
        reform(piece, animated: false)
        let drop = PieceShape.drop
        if piece.state.form == .drop { piece.host.setArea(NSRect(x: -drop.width / 2, y: -drop.height / 2, width: drop.width, height: drop.height), radius: drop.radius) }
        return piece
    }

    private func windowCenter(_ piece: Piece) -> CGPoint { desk().down(NSPoint(x: piece.panel.frame.midX, y: piece.panel.frame.midY)) }

    private func show(_ piece: Piece) {
        place(piece, on: desk())
        if !piece.isHidden { piece.panel.orderFrontRegardless() }
    }

    private func lift(_ piece: Piece) {
        piece.panel.level = PiecePanel.moving
        piece.panel.orderFrontRegardless()
    }

    private func reveal(_ piece: Piece) {
        guard !piece.state.isShown else { return }
        // The first frame is laid out hidden, so the fade has somewhere to start from.
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.18)) { piece.state.isShown = true } }
    }

    fileprivate func menu(for piece: Piece) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ isOn: Bool = false, _ action: @escaping () -> Void) {
            let item = PieceMenuItem(title: title, action)
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        for form in piece.state.activity.pieceForms {
            let title = switch form { case .drop: "Small"; case .card: "Medium"; case .full: "Large" }
            add(title, form == piece.form) { [weak self, weak piece] in if let piece { self?.setForm(piece, form) } }
        }
        menu.addItem(.separator())
        add("Put Back in the Notch") { [weak self, weak piece] in if let piece { self?.goHome(piece) } }
        if pieces.count > 1 { add("Put All Back in the Notch") { [weak self] in self?.dockAll() } }
        return menu
    }
}

private func + (point: CGPoint, offset: CGSize) -> CGPoint { CGPoint(x: point.x + offset.width, y: point.y + offset.height) }
private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

extension PieceController.Desk {
    @MainActor static var current: Self {
        let screens = NSScreen.screens, top = screens.first?.frame.maxY ?? 0
        func turned(_ frame: NSRect) -> CGRect { CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height) }
        let rooms = screens.map { PieceRoom(display: $0.lastingName, bounds: turned($0.frame), frame: turned($0.visibleFrame)) }
        let island = IslandPlacement.current()?.screenFrame
        return Self(rooms: rooms, home: screens.first { $0.frame == island }?.lastingName ?? rooms.first?.display ?? "", top: top)
    }

    func room(at point: CGPoint) -> PieceRoom? { rooms.first { $0.bounds.contains(point) } }
}

private extension NSScreen {
    /// Its number changes from start to start, and its UUID does not.
    var lastingName: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// One activity outside the island: its window, where it is and what form it has.
@MainActor
final class Piece {
    let id: ActivityID
    let state: PieceState
    let capture = PanelCapture()
    fileprivate(set) var motion: PieceMotion
    fileprivate(set) var panel: PiecePanel!
    fileprivate(set) var host: PieceHostView!
    fileprivate(set) var neckPanel: NeckPanel?
    /// The form it keeps. News and the pointer can make it larger for a while.
    fileprivate(set) var form = PieceForm.card
    /// Nil until it has rested somewhere.
    fileprivate(set) var place: PiecePlace?
    fileprivate(set) var isGoingHome = false
    fileprivate(set) var isHidden = false
    /// Larger for as long as the pointer or the news lasts.
    fileprivate var reveals: PieceForm?
    /// Open to its full size for what an agent asks.
    fileprivate var isAsked = false
    /// When the answers on this piece last changed or came within reach, in system uptime.
    fileprivate var offeredSince = -TimeInterval.infinity
    fileprivate var wasReadable = false
    /// The hand that dropped it has not left it since.
    fileprivate var isJustPut = false
    /// What was asked, and how many answers were waited for, when the user last chose a size.
    fileprivate var seen: (asks: String, waiting: Int)?
    /// Opens it for a pointer that rests on it, or closes it after one that left.
    fileprivate var waiting: DispatchWorkItem?
    fileprivate var stopFrames: (() -> Void)?
    /// A grab cancels the move after a fade or the time limit on a flight back to the notch.
    fileprivate var pendingPlacement: DispatchWorkItem? {
        didSet { oldValue?.cancel() }
    }
    /// Where the hand took hold, how far from there it got, and what the press did as a click.
    fileprivate var grabbedAt = CGPoint.zero
    fileprivate var reach = 0.0
    fileprivate var click: IslandEvent?

    fileprivate init(activity: Activity, state: PieceState, motion: PieceMotion) {
        id = activity.id
        self.state = state
        self.motion = motion
    }

    /// Whether a display link runs for it.
    var isMoving: Bool { stopFrames != nil }
}

/// Holds one piece. It never takes the keyboard and never makes Lilt the active app.
final class PiecePanel: NSPanel, CapturedByRule {
    /// Under the island, which it comes out of and goes into, and over all else.
    static let moving = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 2)

    init(size: NSSize, content: NSView) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setUpAsOverlay(level: Self.moving)
        allowsToolTipsWhenApplicationIsInactive = true
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Draws a neck, or the end of one, below the notch. Clicks go through it.
final class NeckPanel: NSPanel, CapturedByRule {
    private let shape = CAShapeLayer()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setUpAsOverlay(level: NSWindow.Level(rawValue: PiecePanel.moving.rawValue - 1))
        ignoresMouseEvents = true
        let view = NSView()
        view.wantsLayer = true
        shape.fillColor = .black
        view.layer?.addSublayer(shape)
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The points of `outline` are where the drop is: from the top of the first display, y going down.
    func draw(_ outline: [PieceNeck.Step]?, top: Double) {
        let left = frame.minX, bottom = frame.minY
        shape.show(outline) { CGPoint(x: $0.x - left, y: top - $0.y - bottom) }
    }
}

private extension NSPanel {
    func setUpAsOverlay(level: NSWindow.Level) {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
    }
}

private extension CAShapeLayer {
    func show(_ steps: [PieceNeck.Step]?, _ place: (CGPoint) -> CGPoint) {
        var new: CGMutablePath?
        if let steps {
            let path = CGMutablePath()
            for step in steps {
                switch step {
                case .move(let to): path.move(to: place(to))
                case .line(let to): path.addLine(to: place(to))
                case .curve(let first, let second, let to): path.addCurve(to: place(to), control1: place(first), control2: place(second))
                }
            }
            path.closeSubpath()
            new = path
        }
        guard new != nil || path != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        path = new
        CATransaction.commit()
    }
}

/// A piece's view: the SwiftUI content, the end of a neck behind it, and the hand and the pointer on it.
final class PieceHostView: NSView {
    private let hosting: FirstMouseHostingView<AnyView>
    private let tail = CAShapeLayer()
    private weak var piece: Piece?
    private weak var controller: PieceController?
    private var tracking: NSTrackingArea?
    /// Where the piece is, from the middle of the window.
    private var area = NSRect.zero
    private var radius = 0.0
    private var pressedAt: NSPoint?
    private var monitor: Any?
    private var pinch = 0.0

    init(view: AnyView, piece: Piece, controller: PieceController) {
        hosting = FirstMouseHostingView(rootView: view)
        self.piece = piece
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        tail.fillColor = .black
        layer?.addSublayer(tail)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var place: NSRect { area.offsetBy(dx: bounds.midX, dy: bounds.midY) }

    func setArea(_ area: NSRect, radius: Double) {
        self.area = area
        self.radius = radius
        updateTrackingAreas()
    }

    func draw(tail steps: [PieceNeck.Step]?, around center: CGPoint) {
        let middle = NSPoint(x: bounds.midX, y: bounds.midY)
        tail.show(steps) { CGPoint(x: middle.x + $0.x - center.x, y: middle.y - $0.y + center.y) }
    }

    /// Whether a point is on the piece, and not in a corner that its outline leaves out.
    private func isOnPiece(_ point: NSPoint) -> Bool {
        let place = place
        guard place.contains(point) else { return false }
        let x = max(0, place.minX + radius - point.x, point.x - place.maxX + radius)
        let y = max(0, place.minY + radius - point.y, point.y - place.maxY + radius)
        return hypot(x, y) <= radius + 1
    }

    /// The buttons take their own presses, and the rest of the piece is a handle.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOnPiece(convert(point, from: superview)) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let new = NSTrackingArea(rect: place, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(new)
        tracking = new
        super.updateTrackingAreas()
        pointerMayHaveMoved()
    }

    override func mouseEntered(with event: NSEvent) { pointerMayHaveMoved() }
    override func mouseExited(with event: NSEvent) { pointerMayHaveMoved() }

    /// The piece moves and changes its size under a pointer that stands still, which AppKit does not tell.
    func pointerMayHaveMoved() {
        guard let piece, let controller, let window, window.isVisible else { return }
        let point = convert(window.convertPoint(fromScreen: controller.mouse()), from: nil)
        controller.pointer(piece, isInside: place.contains(point))
    }

    // MARK: The hand

    override func mouseDown(with event: NSEvent) {
        guard let piece, let controller, !piece.motion.isInHand else { return }
        // In flight it is caught at once.
        if piece.isMoving { return controller.grab(piece, at: controller.mouse()) }
        pressedAt = controller.mouse()
        endPress()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown]) { [weak self] event in
            switch event.type {
            case .leftMouseDragged: self?.dragged()
            case .leftMouseUp: self?.lifted(clicks: event.clickCount)
            default: self?.endPress()
            }
            return event
        }
    }

    private func endPress() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func dragged() {
        guard let piece, let controller, let pressedAt, !piece.motion.isInHand else { return }
        let now = controller.mouse()
        guard hypot(now.x - pressedAt.x, now.y - pressedAt.y) > 3 else { return }
        self.pressedAt = nil
        endPress()
        controller.grab(piece, at: pressedAt)
    }

    func lifted(clicks: Int) {
        endPress()
        guard let piece, let controller, pressedAt != nil else { return }
        pressedAt = nil
        controller.clicked(piece, times: clicks)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let piece, let controller else { return }
        NSMenu.popUpContextMenu(controller.menu(for: piece), with: event, for: self)
        pointerMayHaveMoved()
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let piece, let controller else { return false }
        controller.menu(for: piece).popUp(positioning: nil, at: NSPoint(x: place.midX, y: place.midY), in: self)
        return true
    }

    /// Two fingers apart make it larger, together smaller, a form at a time.
    override func magnify(with event: NSEvent) {
        guard let piece, let controller else { return }
        if event.phase == .began { pinch = 0 }
        pinch += event.magnification
        guard abs(pinch) > 0.22 else { return }
        let forms = piece.state.activity.pieceForms, index = (forms.firstIndex(of: piece.state.form) ?? 0) + (pinch > 0 ? 1 : -1)
        pinch = 0
        if forms.indices.contains(index) { controller.setForm(piece, forms[index]) }
    }
}

private final class PieceMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func chosen() { run() }
}
