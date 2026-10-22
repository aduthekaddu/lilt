import AppKit
import LiltCore
import Observation
import SwiftUI

/// What the SwiftUI layer reads. `geometry` changes inside spring transactions and drives
/// the silhouette; `contentSize` changes without animation so content is laid out once at
/// its final size and revealed by the animated clip instead of being re-laid out every frame.
@MainActor @Observable
final class IslandViewState {
    var presentation: Presentation = .dormant
    var geometry: IslandGeometry
    var contentSize: CGSize
    var isBreathing = false
    /// The HUD while the island is open, shown in its header. Nil while closed: then the HUD is the presentation.
    var openHUD: HUDState?
    var pages: [PageLabel] = []
    var visualizerMode: VisualizerMode = .smooth
    var highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var surface = SurfaceStyle.black
    /// The user's fixed accent; nil follows the artwork.
    var accent: ActivityColor?
    var openSize = OpenSize.standard
    /// Whether the glass view exists: set as the island starts opening on glass, cleared once a
    /// close has settled, so the glass shrinks with the silhouette instead of vanishing early.
    var glassMounted = false
    var notch: NotchMetrics
    var motion = MotionSystem()
    /// Bumped on every presentation change; views use it to key content transitions.
    var revision = 0
    /// Whether the morph layer reports where it draws shared elements (debug interface only).
    var reportsMorphFrames = false
    /// The sideways page gesture the host is driving. Idle until a gesture starts.
    var pageSwipe = PageSwipeReading()
    /// Activities by id, so a neighbouring page can be built during a swipe. Updated on every render.
    var activitiesByID: [ActivityID: Activity] = [:]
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
    private var outsideClickMonitor: Any?
    var onGeometryTarget: ((IslandGeometry) -> Void)?
    var onEvent: ((IslandEvent) -> Void)?
    /// Called after every event with the new model.
    var onModelChange: ((IslandModel) -> Void)?
    /// Called when the open page changes, before the view animates. The previous page is nil when
    /// the island opens; the new page is nil when it closes.
    var onExpandedPage: ((ExpandedPage?, ExpandedPage?) -> Void)?
    private var expandedPage: ExpandedPage?
    /// While a sideways swipe is moving, the driver owns the silhouette. `render` still publishes
    /// the presentation (so the header can slide) but does not spring the shape: the content spring
    /// the driver samples does not overshoot, and the shift spring does.
    var pageSwipeDrivesShape = false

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
            let wasExpanded = model.isExpanded
            let effects = model.reduce(next, now: Date())
            if !wasExpanded, model.isExpanded { expansionCount += 1 }
            perform(effects)
            render()
            onModelChange?(model)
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

    func updateAppearance(surface: SurfaceStyle, accent: ActivityColor?) {
        if state.surface != surface { state.surface = surface }
        if state.accent != accent { state.accent = accent }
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

    /// Reducer timers and render-settling callbacks still pending, for leak checks in the debug state.
    var pendingWork: Int { timers.count + pendingSettles }

    /// Render-settling callbacks scheduled and not yet run.
    private var pendingSettles = 0

    var canvasSize: CGSize {
        let size = layout.canvasSize
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    // MARK: - Rendering

    private func render(force: Bool = false) {
        var catalog: [ActivityID: Activity] = [:]
        catalog.reserveCapacity(model.activities.count)
        for activity in model.activities.ranked { catalog[activity.id] = activity }
        if state.activitiesByID != catalog { state.activitiesByID = catalog }
        let pageNow = model.isExpanded ? model.expansion.page : nil
        if pageNow != expandedPage {
            let previous = expandedPage
            expandedPage = pageNow
            onExpandedPage?(previous, pageNow)
        }

        let presentation = model.presentation
        let breathing = model.isBreathing
        let target = layout.geometry(for: presentation, breathing: breathing)
        let presentationChanged = presentation != state.presentation
        let pages = PageLabel.labels(for: model)
        let openHUD = model.isExpanded ? model.hud : nil
        if state.openHUD != openHUD { state.openHUD = openHUD }
        // The blended shape is not the presentation's shape, so this has to win over the mismatch
        // check below. Otherwise every finger sample would start the shift spring back to the page.
        if pageSwipeDrivesShape, presentation.kind == .expanded {
            if state.usesGlass, !state.glassMounted { state.glassMounted = true }
            if presentationChanged || breathing != state.isBreathing {
                withAnimation(state.animation(.shift)) {
                    state.presentation = presentation
                    state.isBreathing = breathing
                    if presentationChanged { state.revision += 1 }
                }
            }
            if state.pages != pages { state.pages = pages }
            return
        }
        guard force || presentationChanged || breathing != state.isBreathing || target != state.geometry else {
            if state.pages != pages { state.pages = pages }
            return
        }

        let oldKind = state.presentation.kind
        let token: MotionToken
        if oldKind != presentation.kind {
            token = MotionSystem.token(from: oldKind, to: presentation.kind)
        } else if breathing != state.isBreathing {
            token = .micro
        } else {
            token = .shift
        }

        // Content is laid out at the final size before the silhouette starts moving.
        var noAnimation = Transaction()
        noAnimation.disablesAnimations = true
        withTransaction(noAnimation) {
            state.contentSize = CGSize(width: max(target.width, state.geometry.width), height: max(target.height, state.geometry.height))
            // The glass goes in before the silhouette moves; its parent's clip follows the spring.
            if presentation.kind == .expanded, state.usesGlass, !state.glassMounted { state.glassMounted = true }
        }
        withAnimation(state.animation(token)) {
            state.presentation = presentation
            state.isBreathing = breathing
            state.geometry = target
            if presentationChanged { state.revision += 1 }
        }
        if state.pages != pages { state.pages = pages }
        // Once the shape has settled, shrink the content frame to the shape again.
        let settle = state.motion.spring(token).settlingTime()
        let revision = state.revision
        pendingSettles += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self else { return }
            self.pendingSettles -= 1
            guard self.state.revision == revision else { return }
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                self.state.contentSize = CGSize(width: self.state.geometry.width, height: self.state.geometry.height)
                // A close has settled under solid black, so the glass can go without a visible change.
                if self.state.glassMounted, self.state.presentation.kind != .expanded { self.state.glassMounted = false }
            }
        }
        onGeometryTarget?(target)
    }

    /// The next presentation change must not be caught by a settle that is already waiting to
    /// put the content frame back. Called before the commit's own render.
    func beginSwipeShape() {
        guard !pageSwipeDrivesShape else { return }
        pageSwipeDrivesShape = true
        state.revision += 1
    }

    /// One sample of the silhouette. Width and height follow the finger; nothing here springs.
    func updateSwipeShape(_ geometry: IslandGeometry) {
        if !pageSwipeDrivesShape {
            pageSwipeDrivesShape = true
            state.revision += 1
        }
        let size = CGSize(width: geometry.width, height: geometry.height)
        guard state.geometry != geometry || state.contentSize != size else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            state.geometry = geometry
            state.contentSize = size
        }
        onGeometryTarget?(geometry)
    }

    /// The slide is over. The shape is already the page now showing, so this only drops the driver
    /// and pins that page's real size. No spring: a spring here is the pop at the end of the swipe.
    func endSwipeShape() {
        guard pageSwipeDrivesShape else { return }
        pageSwipeDrivesShape = false
        let target = layout.geometry(for: model.presentation, breathing: model.isBreathing)
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            state.geometry = target
            state.contentSize = CGSize(width: target.width, height: target.height)
        }
        onGeometryTarget?(target)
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
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            case .cancel(let slot):
                timers.removeValue(forKey: slot)?.work.cancel()
            case .haptic(let kind):
                let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
                case .expand: .alignment
                case .alert: .generic
                case .levelEdge: .levelChange
                }
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            case .watchOutsideClicks(let on):
                watchOutsideClicks(on)
            }
        }
    }

    /// A global monitor exists only while the island is expanded, so idle costs nothing.
    private func watchOutsideClicks(_ on: Bool) {
        if on, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.clickedOutside) }
            }
        } else if !on, let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }
}
