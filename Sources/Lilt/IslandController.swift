import AppKit
import LiltCore
import Observation
import SwiftUI

/// What the SwiftUI layer reads. `geometry` changes inside spring transactions and drives
/// the silhouette; `contentSize` changes without animation so content is laid out once at
/// its final size and revealed by the animated clip instead of being re-laid out every frame.
@MainActor @Observable
final class IslandViewState {
    /// Current Swift 6 compilers use a declared `_$observationRegistrar` instead of generating
    /// one. That is observed macro behaviour, not a documented extension point. This object and
    /// `ArtworkProvider` are the two that declare `StoreThenNotifyRegistrar`, so a view rendered
    /// during a notification reads the value just stored.
    @ObservationIgnored private let _$observationRegistrar = StoreThenNotifyRegistrar()
    var presentation: Presentation = .dormant
    /// What the island shows when closed, kept current during interactive vertical pulls.
    var closedPresentation: Presentation = .dormant
    var geometry: IslandGeometry
    var contentSize: CGSize
    /// The part of the closed island under the pointer.
    var hover = Pointer.outside
    /// The HUD while the island is open, shown in its header. Nil while closed: then the HUD is the presentation.
    var openHUD: HUDState?
    var headerAlert: Activity?
    /// The pages sliding through the open island. Nil at rest, and always with Reduce Motion.
    var slide: PageSlide?
    /// The same for the agents on their page.
    var agentSlide: AgentSlide?
    /// Interactive vertical pull state while fingers stretch or glide the island. Nil at rest and with Reduce Motion.
    var verticalPull: VerticalPullView?
    var pages: [PageLabel] = []
    /// Whether two live activities can be shown side by side in Duo view.
    var canShowDuo = false
    /// The action button the keyboard is on.
    var selectedAction: String?
    var shelfSelection = ShelfSelection()
    var visualizerMode: VisualizerMode = .smooth
    var highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var surface = SurfaceStyle.black
    /// The user's fixed accent; nil follows the artwork.
    var accent: ActivityColor?
    /// Subtle activity-tinted specular rim on the open and peeking island.
    var ambientGlow = false
    /// Minimal progress hairline along the bottom rim of the closed island.
    var ambientProgress = true
    /// Mirrors macOS Low Power Mode so ambient timelines drop to 0 Hz.
    var isLowPowerMode = false
    /// Whether Pip is shown on the open Home page.
    var showsCompanion = false
    /// The calendar's events for the next hours. Empty unless the user turned the calendar on.
    var agenda: [CalendarEventFacts] = []
    var openSize = OpenSize.standard
    /// Whether the glass view exists: set as the island starts opening on glass, cleared once a
    /// close has settled, so the glass shrinks with the silhouette instead of vanishing early.
    var glassMounted = false
    var notch: NotchMetrics
    var motion = MotionSystem()
    /// Bumped on every presentation change; views use it to key content transitions.
    /// A geometry settle does not watch this. A play or pause during a close must not
    /// cancel the callback that takes the glass back down.
    var revision = 0
    /// Whether the morph layer reports where it draws shared elements (debug interface only).
    var reportsMorphFrames = false
    /// The last frames the morph layer reported. Not observed: writing it never re-renders.
    @ObservationIgnored var morphFrames: [MorphFrame] = []
    /// Which anchor each shared element follows. The content view updates it as it renders each
    /// presentation; the controller does not, since it also sees presentations SwiftUI skips.
    /// Not observed, so updating it never causes a render.
    @ObservationIgnored var morphSources = MorphSources()
    /// The presentation the content view last laid out, and whether laying it out changed the open
    /// island's page (`renderSwapsPage`). Not observed, for the same reason as `morphSources`.
    @ObservationIgnored var laidOut: Presentation?
    @ObservationIgnored var laidOutSwapsPage = false

    init(notch: NotchMetrics) {
        self.notch = notch
        let geometry = IslandLayout(notch: notch).geometry(for: .dormant)
        self.geometry = geometry
        contentSize = CGSize(width: geometry.width, height: geometry.height)
    }

    func animation(_ token: MotionToken) -> Animation {
        let spring = motion.spring(token)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }

    /// Whether the open island is glass: chosen, supported, and Reduce Transparency is off.
    var usesGlass: Bool { surface == .glass && SurfaceStyle.glassAvailable && !reduceTransparency }
}

/// Owns the island model and is the only thing that changes it. Turns reducer effects into
/// timers, haptics and monitors, and publishes each new presentation with the right spring.
@MainActor
final class IslandController {
    private(set) var model: IslandModel
    let state: IslandViewState
    private(set) var layout: IslandLayout
    private var timers: [TimerSlot: (serial: UInt64, work: DispatchWorkItem)] = [:]
    /// Starts reporting clicks outside Lilt and returns what stops it. Tests replace it, so a click
    /// on the Mac they run on does not close their island.
    var watchClicks: (_ onClick: @escaping () -> Void) -> (() -> Void)? = { onClick in
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in onClick() }
            .map { monitor in { NSEvent.removeMonitor(monitor) } }
    }
    private var stopWatchingClicks: (() -> Void)?
    var onGeometryTarget: ((IslandGeometry) -> Void)?
    var onEvent: ((IslandEvent) -> Void)?
    /// Called after every event with the new model.
    var onModelChange: ((IslandModel) -> Void)?
    /// Called after it, while a source follows the island (`ActivityHost.follow`).
    var onFollow: ((IslandModel) -> Void)?
    /// True asks the panel to become key without activating Lilt. False asks it to give key status up.
    var onKeyboardFocus: ((Bool) -> Void)?
    /// The keyboard pressed one of an activity's action buttons.
    var onAction: ((ActivityID, String) -> Void)?
    /// Plays a tactile sound cue paired with island transitions. Nil in tests.
    var onSound: ((SoundCue) -> Void)?

    init(notch: NotchMetrics, behavior: IslandBehavior, motion: MotionSystem, openSize: OpenSize = .standard) {
        model = IslandModel(behavior: behavior)
        layout = IslandLayout(notch: notch, openSize: openSize)
        state = IslandViewState(notch: notch)
        state.motion = motion
        state.openSize = openSize
    }

    /// Events sent while another is being handled (rendering moves the tracking area, which
    /// can report the pointer) wait their turn, so each one sees a settled model.
    private var queued: [IslandEvent] = []
    private var isSending = false
    /// The activity whose buttons can be pressed, and what they answer: drawn in its peek or on its
    /// page, or only offered to VoiceOver by the wings.
    private enum Offer: Equatable { case none, drawn(ActivityID, asks: String?), spoken(ActivityID, asks: String?) }
    private var offer: Offer {
        switch model.presentation {
        case .peek(let activity, _, _), .expanded(_, let activity?, _): .drawn(activity.id, asks: activity.content.asks)
        case .compact(let activity, _, _): .spoken(activity.id, asks: activity.content.asks)
        case .hidden, .dormant, .hud, .expanded: .none
        }
    }
    /// Since when it has been that offer, in system uptime.
    private(set) var offeredSince = -TimeInterval.infinity
    /// Tests replace it.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Runs the reducer's timers that measure time on screen. Tests that draw frame by frame replace it.
    var after: (_ delay: TimeInterval, _ work: DispatchWorkItem) -> Void = {
        DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
    }
    /// Times the island has opened, for the debug interface.
    private(set) var expansionCount = 0

    func send(_ event: IslandEvent) {
        queued.append(event)
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        while !queued.isEmpty {
            let next = queued.removeFirst()
            onEvent?(next)
            let wasExpanded = model.isExpanded, oldOffer = offer
            let effects = model.reduce(next, now: Date())
            if !wasExpanded, model.isExpanded { expansionCount += 1 }
            if offer != oldOffer { offeredSince = uptime() }
            perform(effects)
            render()
            onModelChange?(model)
            onFollow?(model)
        }
    }

    func updateNotch(_ notch: NotchMetrics) {
        guard notch != layout.notch else { return }
        layout = IslandLayout(notch: notch, openSize: layout.openSize)
        state.notch = notch
        render(force: true)
    }

    /// The canvas is sized for the largest open size, so only the shape changes: an open
    /// island springs to its new size, a closed one is untouched.
    func updateOpenSize(_ openSize: OpenSize) {
        guard openSize != layout.openSize else { return }
        layout = IslandLayout(notch: layout.notch, openSize: openSize)
        state.openSize = openSize
        render(force: true)
    }

    func updateAppearance(surface: SurfaceStyle, accent: ActivityColor?, ambientGlow: Bool? = nil, ambientProgress: Bool? = nil) {
        if state.surface != surface { state.surface = surface }
        if state.accent != accent { state.accent = accent }
        if let ambientGlow, state.ambientGlow != ambientGlow { state.ambientGlow = ambientGlow }
        if let ambientProgress, state.ambientProgress != ambientProgress { state.ambientProgress = ambientProgress }
        syncGlass()
    }

    func updateReduceTransparency(_ reduce: Bool) {
        if state.reduceTransparency != reduce { state.reduceTransparency = reduce }
        syncGlass()
    }

    /// After a change of style: an open island gains or loses its glass at once. A closing one
    /// keeps it until its settle removes it.
    private func syncGlass() {
        if !state.usesGlass {
            if state.glassMounted { state.glassMounted = false }
        } else if state.presentation.kind == .expanded, !state.glassMounted {
            state.glassMounted = true
        }
    }

    func updateMotion(_ motion: MotionSystem) {
        state.motion = motion
    }

    /// Reducer timers, render-settling callbacks and a glide's frames still pending, for leak checks in the debug state.
    var pendingWork: Int { timers.count + pendingSettles + glides.values.count { $0.stop != nil } }

    /// Render-settling callbacks scheduled and not yet run.
    private var pendingSettles = 0
    /// Bumped only when the silhouette springs. The settle callback captured with a value
    /// still runs after a content update, and a later spring replaces it.
    private var shapeGeneration: UInt64 = 0

    var canvasSize: CGSize {
        let size = layout.canvasSize
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    // MARK: - Sliding pages

    /// Calls back before each frame the display draws, with the seconds since the last one drawn before
    /// the first call, until what it returns is called. The host view supplies it; tests replace it.
    var everyFrame: (_ draw: @escaping (TimeInterval) -> Void) -> (() -> Void)? = { _ in nil }
    private enum Sliding { case pages, agents, verticalPull }
    /// The glides being drawn, where they end and how far they have got.
    private var glides: [Sliding: (page: AnyHashable, curve: SwipeGlide, elapsed: TimeInterval, stop: (() -> Void)?)] = [:]

    /// Two fingers began to scroll over the open island.
    func pageSwipeBegan(at time: TimeInterval) {
        send(.pageSwipe(.began(drawn: state.slide?.offset ?? 0,
                               distance: IslandLayout.pageDistance(notch: layout.notch, openSize: layout.openSize), at: time)))
    }

    /// Two fingers began to scroll where they go from agent to agent.
    func agentSwipeBegan(at time: TimeInterval) {
        send(.agentSwipe(.began(drawn: state.agentSlide?.offset ?? 0, distance: IslandLayout.agentDistance(openSize: layout.openSize), at: time)))
    }

    /// Two fingers began a vertical pull gesture over the island.
    func verticalPullBegan(at time: TimeInterval) {
        let closed = layout.geometry(for: model.closedPresentation)
        let page = model.verticalPullTargetPage(now: Date())
        let open = layout.geometry(for: openPresentation(for: page))
        let distance = layout.verticalPullDistance(from: closed, to: open)
        let progress = state.verticalPull?.progress ?? (model.isExpanded ? 1.0 : 0.0)
        send(.verticalPull(.began(progress: progress, distance: distance, at: time)))
    }

    private func openPresentation(for page: ExpandedPage) -> Presentation {
        switch page {
        case .activity(let id): .expanded(page: page, activity: model.shown(id))
        case .duo(let first, let second): .expanded(page: page, activity: model.shown(first), secondary: model.shown(second))
        case .dropZone: .expanded(page: .dropZone, activity: model.activities[IslandModel.shelfID])
        case .home: .expanded(page: .home, activity: nil)
        }
    }

    /// Where the pages are to be drawn now: where the fingers hold them, or as far as they have glided.
    private func slideToDraw() -> PageSlide? {
        guard !state.motion.reduceMotion, var slide = model.pageSlide else { return nil }
        if case .settling(let settle) = model.pageSwipe {
            slide.offset = settle.glide.offset(at: glides[.pages]?.elapsed ?? 0)
        }
        return slide
    }

    private func agentSlideToDraw() -> AgentSlide? {
        guard !state.motion.reduceMotion, var slide = model.agentSlide else { return nil }
        if case .settling(let settle) = model.agentSwipe {
            slide.offset = settle.glide.offset(at: glides[.agents]?.elapsed ?? 0)
        }
        return slide
    }

    private func verticalPullToDraw() -> VerticalPullView? {
        guard !state.motion.reduceMotion else { return nil }
        return model.verticalPullView(at: glides[.verticalPull]?.elapsed ?? 0)
    }

    /// Starts and stops a glide's frames, which keep the pages and the outline moving exactly as the
    /// fingers did. SwiftUI's own animations cannot be caught: one goes on under a value set by hand.
    private func follow<Page>(_ swipe: Swipe<Page>, _ sliding: Sliding, draw: @escaping (IslandController) -> Void) {
        guard case .settling(let settle) = swipe, !state.motion.reduceMotion else {
            glides.removeValue(forKey: sliding)?.stop?()
            return
        }
        if let glide = glides[sliding], glide.curve == settle.glide, glide.page == AnyHashable(settle.page) { return }
        glides[sliding]?.stop?()
        glides[sliding] = (settle.page, settle.glide, 0, nil)
        glides[sliding]?.stop = everyFrame { [weak self] elapsed in
            guard let self, self.glides[sliding] != nil else { return }
            self.glides[sliding]?.elapsed = elapsed
            if elapsed >= settle.glide.duration {
                self.glides[sliding]?.stop?()
                self.glides[sliding]?.stop = nil
            }
            draw(self)
        }
        if sliding == .pages { shapeSettles(after: settle.glide.duration) }
    }

    private func followVerticalPull() {
        guard case .settling(let settle) = model.verticalPull, !state.motion.reduceMotion else {
            glides.removeValue(forKey: .verticalPull)?.stop?()
            return
        }
        let key = AnyHashable("\(settle.targetPage)-\(settle.goal)")
        if let glide = glides[.verticalPull], glide.curve == settle.glide, glide.page == key { return }
        glides[.verticalPull]?.stop?()
        glides[.verticalPull] = (key, settle.glide, 0, nil)
        glides[.verticalPull]?.stop = everyFrame { [weak self] elapsed in
            guard let self, self.glides[.verticalPull] != nil else { return }
            self.glides[.verticalPull]?.elapsed = elapsed
            if elapsed >= settle.glide.duration {
                self.glides[.verticalPull]?.stop?()
                self.glides[.verticalPull]?.stop = nil
            }
            self.drawVerticalPull()
        }
        shapeSettles(after: settle.glide.duration)
    }

    private func drawVerticalPull() {
        let pull = verticalPullToDraw()
        let closedPresentation = model.closedPresentation
        let presentation = model.presentation
        let pages = PageLabel.labels(for: model)
        let openHUD = model.isExpanded ? model.hud : nil
        let alert = model.headerAlert
        let canShowDuo = model.canShowDuo
        if state.closedPresentation != closedPresentation { state.closedPresentation = closedPresentation }
        if state.canShowDuo != canShowDuo { state.canShowDuo = canShowDuo }
        if state.openHUD != openHUD { state.openHUD = openHUD }
        if state.headerAlert != alert { state.headerAlert = alert }
        if state.pages != pages { state.pages = pages }
        guard let pull else {
            if state.verticalPull != nil { state.verticalPull = nil }
            return
        }
        let closed = layout.geometry(for: closedPresentation)
        let open = layout.geometry(for: .expanded(page: pull.targetPage, activity: pull.targetActivity, secondary: pull.targetSecondary))
        let target = layout.geometry(pulling: pull, closed: closed, open: open)
        makeRoom(for: open)
        quietly {
            if state.usesGlass, pull.progress > 0.05, !state.glassMounted { state.glassMounted = true }
        }
        if state.presentation != presentation {
            state.presentation = presentation
            state.revision += 1
        }
        if state.verticalPull != pull { state.verticalPull = pull }
        if state.geometry != target { state.geometry = target }
    }

    /// Only the page's own content moves, so the outline stays.
    private func drawAgentSlide() {
        let slide = agentSlideToDraw(), presentation = model.presentation
        // As for pages: an agent that comes into view is the same picture, counted from another agent.
        if state.presentation != presentation {
            state.presentation = presentation
            state.revision += 1
        }
        if state.agentSlide != slide { state.agentSlide = slide }
    }

    private func drawSlide() {
        let slide = slideToDraw()
        let presentation = model.presentation
        let target = slide.map { layout.geometry(for: presentation, sliding: $0) } ?? layout.geometry(for: presentation)
        if state.geometry != target { makeRoom(for: target) }
        // Set without an animation: one here would also move the pages, if a frame of the glide is set
        // before SwiftUI has drawn this. What the header changes brings its own.
        if Presentation.swapsPage(from: state.presentation, to: presentation) {
            // The page beside has come to the front. It is the same picture, counted from another page.
            state.presentation = presentation
            state.revision += 1
        }
        if state.slide != slide { state.slide = slide }
        if state.geometry != target { state.geometry = target }
    }

    private func quietly(_ change: () -> Void) {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet, change)
    }

    // MARK: - Rendering

    private func render(force: Bool = false) {
        // Also while pages slide: the pointer is on the page that is arriving, not on the shape between two pages.
        defer { onGeometryTarget?(layout.restingGeometry(for: model)) }
        let presentation = model.presentation
        let closedPresentation = model.closedPresentation
        let hover = model.hover
        let canShowDuo = model.canShowDuo
        if state.closedPresentation != closedPresentation { state.closedPresentation = closedPresentation }
        if state.canShowDuo != canShowDuo { state.canShowDuo = canShowDuo }
        follow(model.pageSwipe, .pages) { $0.drawSlide() }
        follow(model.agentSwipe, .agents) { $0.drawAgentSlide() }
        followVerticalPull()
        if verticalPullToDraw() != nil {
            drawVerticalPull()
            return
        }
        if state.verticalPull != nil {
            quietly { state.verticalPull = nil }
        }
        let slide = slideToDraw(), agentSlide = agentSlideToDraw()
        // A page that comes any other way than by sliding, such as by its button, is drawn below.
        if slide != state.slide, presentation.kind == .expanded,
           slide != nil || !Presentation.swapsPage(from: state.presentation, to: presentation) {
            drawSlide()
        }
        // The same goes for an agent that comes to the front on its own.
        if agentSlide != nil || state.agentSlide != nil, presentation.kind == .expanded,
           agentSlide != nil || presentation.agentInView == state.presentation.agentInView {
            drawAgentSlide()
        }
        let target = slide.map { layout.geometry(for: presentation, sliding: $0) } ?? layout.geometry(for: presentation, hover: hover)
        let presentationChanged = presentation != state.presentation
        let pages = PageLabel.labels(for: model)
        let openHUD = model.isExpanded ? model.hud : nil
        if state.openHUD != openHUD { state.openHUD = openHUD }
        let alert = model.headerAlert
        if state.headerAlert != alert { state.headerAlert = alert }
        if state.shelfSelection != model.shelfSelection { state.shelfSelection = model.shelfSelection }
        if state.selectedAction != model.selectedAction { state.selectedAction = model.selectedAction }
        guard force || presentationChanged || hover != state.hover || target != state.geometry else {
            if state.pages != pages { state.pages = pages }
            return
        }

        let oldKind = state.presentation.kind
        let token: MotionToken
        if oldKind != presentation.kind {
            token = MotionSystem.token(from: oldKind, to: presentation.kind)
        } else if hover != state.hover {
            token = .micro
        } else {
            token = .shift
        }
        let shapeMoves = hover != state.hover || target != state.geometry

        // Play, pause and a moving playhead leave the silhouette where it is. Putting that
        // assignment in the spring opens one with nowhere to go, and it keeps waking the process
        // after the pixels have stopped. Words, the open page's play button and page changes still
        // animate. The shape is left alone, so a spring already in flight keeps its velocity.
        // Nothing here schedules a settle, bumps `shapeGeneration`, or shrinks the content frame,
        // so a close that is still shrinking the glass runs to the end.
        if !force, !shapeMoves {
            if presentationChanged {
                if presentation.needsContentAnimation(from: state.presentation) {
                    withAnimation(state.animation(token)) {
                        state.presentation = presentation
                        state.slide = slide
                        state.agentSlide = agentSlide
                        state.revision += 1
                    }
                } else {
                    state.presentation = presentation
                    state.agentSlide = agentSlide
                    state.revision += 1
                }
            }
            if state.pages != pages { state.pages = pages }
            return
        }
        // Content is laid out at the final size before the silhouette starts moving.
        makeRoom(for: target)
        quietly {
            // The glass goes in before the silhouette moves; its parent's clip follows the spring.
            if presentation.kind == .expanded, state.usesGlass, !state.glassMounted { state.glassMounted = true }
        }
        withAnimation(state.animation(token)) {
            state.presentation = presentation
            state.hover = hover
            state.slide = slide
            state.agentSlide = agentSlide
            state.geometry = target
            if presentationChanged { state.revision += 1 }
        }
        if state.pages != pages { state.pages = pages }
        shapeSettles(after: state.motion.spring(token).settlingTime())
    }

    /// Makes the content frame hold both the shape on screen and the one it is going to.
    private func makeRoom(for target: IslandGeometry) {
        quietly {
            state.contentSize = CGSize(width: max(target.width, state.geometry.width), height: max(target.height, state.geometry.height))
        }
    }

    /// Once the shape has settled, shrink the content frame to the shape again.
    /// The generation is the shape spring's, not `revision`: a play or pause while this
    /// close is in flight writes a new presentation and must not retire this callback.
    private func shapeSettles(after settle: TimeInterval) {
        shapeGeneration &+= 1
        let generation = shapeGeneration
        pendingSettles += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self else { return }
            self.pendingSettles -= 1
            guard self.shapeGeneration == generation else { return }
            self.quietly {
                self.state.contentSize = CGSize(width: self.state.geometry.width, height: self.state.geometry.height)
                // A close has settled under solid black, so the glass can go without a visible change.
                if self.state.glassMounted, self.state.presentation.kind != .expanded { self.state.glassMounted = false }
            }
        }
    }

    // MARK: - Effects

    private func perform(_ effects: [IslandEffect]) {
        for effect in effects {
            switch effect {
            case .schedule(let token, let delay):
                timers[token.slot]?.work.cancel()
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if self.timers[token.slot]?.serial == token.serial { self.timers[token.slot] = nil }
                        self.send(.timerFired(token))
                    }
                }
                timers[token.slot] = (token.serial, item)
                // An activity expires at a date, so time asleep counts. A HUD, a peek and the
                // collapse delay are lengths of time on screen, so it does not.
                if case .expiry = token.slot {
                    DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
                } else {
                    after(delay, item)
                }
            case .cancel(let slot):
                timers.removeValue(forKey: slot)?.work.cancel()
            case .feedback(let kind):
                let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
                case .expand, .pageTurn, .approve, .drop: .alignment
                case .collapse, .poke, .levelEdge: .levelChange
                case .alert, .voicedAlert, .deny: .generic
                }
                if model.behavior.haptics { NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now) }
                let cue: SoundCue? = switch kind {
                case .expand: .open
                case .collapse: .close
                case .pageTurn: .pageTurn
                case .alert: .approval
                case .voicedAlert: nil
                case .approve: .approve
                case .deny: .deny
                case .poke: .poke
                case .drop: .drop
                case .levelEdge: .levelEdge
                }
                if let cue { onSound?(cue) }
            case .watchOutsideClicks(let on):
                watchOutsideClicks(on)
            case .claimKeyboardFocus:
                onKeyboardFocus?(true)
            case .releaseKeyboardFocus:
                onKeyboardFocus?(false)
            case .performAction(let id, let action):
                onAction?(id, action)
            }
        }
    }

    /// A global monitor exists only while the island is expanded, so idle costs nothing.
    private func watchOutsideClicks(_ on: Bool) {
        if on, stopWatchingClicks == nil {
            stopWatchingClicks = watchClicks { [weak self] in
                MainActor.assumeIsolated { self?.send(.clickedOutside) }
            }
        } else if !on {
            stopWatchingClicks?()
            stopWatchingClicks = nil
        }
    }
}
