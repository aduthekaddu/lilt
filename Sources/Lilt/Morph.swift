import LiltCore
import SwiftUI

// How the island's content morphs between presentations.
//
// Elements that an activity shows in more than one presentation (its artwork, bars, ring,
// remaining time or symbol) are drawn once, in `MorphLayer`, above the presentation's own
// content. Each presentation marks where they belong with a `SharedSlot`, an invisible anchor
// keyed by activity and role. When the presentation changes inside the controller's spring
// transaction, the anchors move and every element follows on that spring, so the silhouette
// and its content arrive together, and an interruption retargets from where they are.
// Everything else fades lightly (`AnyTransition.islandFade`). Titles shown by both the peek and
// the open island are two copies that travel together while they cross-fade (`morphTitle`).
//
// Anchors are made invisible with `opacity(0)`, never `hidden()`: a hidden view is not
// registered as a matched-geometry source, so every element would lose its anchor.
// Each drawn element also has a fixed frame from `MorphMetrics` and is drawn only while the
// current presentation has laid out its anchor, so a missing match can misplace an element
// slightly but never let it grow over the island.

extension MorphMetrics {
    static func frame(_ role: MorphRole, _ activity: Activity, _ stage: MorphStage, _ openSize: OpenSize) -> CGSize {
        let size = size(role, template: activity.content.template, stage: stage, openSize: openSize)
        return CGSize(width: size.width, height: size.height)
    }

    static func artworkRadius(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(13) : 5 }
    static func ringLineWidth(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(5) : 2.5 }
    static func ringGlyph(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(16) : 7 }
    static func timerPointSize(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(30) : 13 }
    static func symbolPointSize(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(18) : 14 }
    static func batteryScale(_ stage: MorphStage, _ openSize: OpenSize) -> CGFloat { stage == .expanded ? openSize.scale(1.9) : 1 }

    static func timerFont(_ stage: MorphStage, _ openSize: OpenSize = .standard) -> Font {
        .system(size: timerPointSize(stage, openSize), weight: .semibold, design: .rounded).monospacedDigit()
    }
}

private struct MorphNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct MorphSourcesKey: EnvironmentKey {
    static let defaultValue = MorphSources()
}

private struct ReportsMorphFramesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The root view's namespace for shared elements. Without it, slots draw their elements in place.
    var morphNamespace: Namespace.ID? {
        get { self[MorphNamespaceKey.self] }
        set { self[MorphNamespaceKey.self] = newValue }
    }

    /// Which anchor each shared element follows (`MorphSources`), set as each presentation renders,
    /// so slots fading out see a change in the same update.
    var morphSources: MorphSources {
        get { self[MorphSourcesKey.self] }
        set { self[MorphSourcesKey.self] = newValue }
    }

    /// Whether shared elements report where they are drawn (debug interface only).
    var reportsMorphFrames: Bool {
        get { self[ReportsMorphFramesKey.self] }
        set { self[ReportsMorphFramesKey.self] = newValue }
    }
}

/// The anchors the presentations on screen have laid out, including any on their way out.
struct MorphAnchorsKey: PreferenceKey {
    static let defaultValue: Set<MorphAnchor> = []
    static func reduce(value: inout Set<MorphAnchor>, nextValue: () -> Set<MorphAnchor>) { value.formUnion(nextValue()) }
}

/// Where each shared element is drawn, in the panel's coordinates. Reported only for the debug interface.
struct MorphFrame: Equatable {
    let anchor: MorphAnchor
    let frame: CGRect

    var json: [String: Any] {
        ["role": anchor.id.role.rawValue, "activity": anchor.id.activity.rawValue, "stage": anchor.stage.rawValue,
         "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
    }
}

struct MorphFramesKey: PreferenceKey {
    static let defaultValue: [MorphFrame] = []
    static func reduce(value: inout [MorphFrame], nextValue: () -> [MorphFrame]) { value.append(contentsOf: nextValue()) }
}

// MARK: - Slots and the layer

extension Presentation {
    /// The activity in the wings, and whether it is peeking. Both are one view, so a peek grows
    /// out of the wings instead of replacing them.
    var wings: (activity: Activity, peeking: Bool)? {
        switch self {
        case .compact(let primary, _, _): (primary, false)
        case .peek(let activity, _, _): (activity, true)
        default: nil
        }
    }
}

/// Where a shared element sits in one presentation. With motion, the slot is an invisible
/// anchor and the element is drawn in `MorphLayer`. With Reduce Motion nothing travels: the
/// element is drawn here and fades with its presentation.
struct SharedSlot: View {
    let activity: Activity
    let role: MorphRole
    let stage: MorphStage
    @Environment(\.morphNamespace) private var namespace
    @Environment(\.islandMotion) private var motion
    @Environment(\.reportsMorphFrames) private var reportsFrames
    @Environment(\.morphSources) private var sources
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        if let namespace, motion?.reduceMotion != true {
            let id = MorphID(activity: activity.id, role: role)
            let anchor = MorphAnchor(id, stage: stage)
            // Exactly one slot per element is the source: the rendered presentation's, or while an
            // element fades out with no counterpart, the one it followed in the last presentation
            // that rendered (never one that was skipped, so never a slot that did not mount). Toggling
            // `isSource` keeps the slot's identity, so a reversed transition hands the source back
            // and the element retargets on the spring from where it is.
            sizing.opacity(0)
                .matchedGeometryEffect(id: id, in: namespace, properties: .position, isSource: sources.isSource(anchor))
                .preference(key: MorphAnchorsKey.self, value: [anchor])
                .accessibilityHidden(true)
        } else {
            sizing.opacity(0)
                .overlay {
                    SharedElement(activity: activity, role: role, stage: stage)
                        .background { if reportsFrames { FrameReporter(anchor: MorphAnchor(MorphID(activity: activity.id, role: role), stage: stage)) } }
                }
        }
    }

    /// The slot takes the element's own size: its fixed frame for artwork, bars and the ring, and
    /// the natural size of the text or glyph otherwise, so the visible text lands where it was.
    @ViewBuilder private var sizing: some View {
        switch (role, activity.content) {
        case (.remaining, .timer(let timer)):
            TimerText(timer: timer, font: MorphMetrics.timerFont(stage, openSize)).fixedSize()
        case (.symbol, .battery(let battery)) where stage == .compact:
            BatteryGlyph(battery: battery)
        case (.symbol, .generic(let generic)) where stage == .compact:
            Image(systemName: generic.symbol).font(.system(size: MorphMetrics.symbolPointSize(stage, openSize), weight: .semibold))
        case (.symbol, .liltlet(let page)) where stage == .compact:
            Image(systemName: page.live?.symbol ?? page.symbol).font(.system(size: MorphMetrics.symbolPointSize(stage, openSize), weight: .semibold))
        default:
            let size = MorphMetrics.frame(role, activity, stage, openSize)
            Color.clear.frame(width: size.width, height: size.height)
        }
    }
}

/// Draws each shared element of the activity on screen once, centred on its slot. When the slot
/// moves, the element follows in the same transaction, on the silhouette's spring. An element
/// whose anchor the current presentation has not laid out is not drawn.
struct MorphLayer: View {
    let presentation: Presentation
    /// The pages sliding through the open island with it.
    let beside: [Presentation]
    let anchors: Set<MorphAnchor>
    let motion: MotionSystem
    /// The presentation being laid out changed the open island's page (`Presentation.swapsPage`).
    let swapsPage: Bool
    /// The agents slide through their page.
    let agentsSlide: Bool
    @Environment(\.morphNamespace) private var namespace
    @Environment(\.reportsMorphFrames) private var reportsFrames

    var body: some View {
        ZStack {
            if let namespace, !motion.reduceMotion {
                ForEach(elements, id: \.id) { element in
                    SharedElement(activity: element.activity, role: element.id.role, stage: element.stage)
                        .background { if reportsFrames { FrameReporter(anchor: MorphAnchor(element.id, stage: element.stage)) } }
                        // Sliding agents each bring their own Pip, which leaves with its card.
                        .opacity(agentsSlide && element.stage == .expanded && element.activity.content.template == .agents ? 0 : 1)
                        .matchedGeometryEffect(id: element.id, in: namespace, properties: .position, isSource: false)
                        // Without a counterpart (to or from a HUD, another activity or another page)
                        // it fades like the rest; on a page change, like the page body. A sliding
                        // page's elements come and go out of sight with it.
                        .transition(beside.isEmpty ? .morphElement(motion, arrivesWithPage: swapsPage, open: element.stage == .expanded) : .identity)
                }
            }
        }
    }

    /// One list, so an element stays the same view when its page comes to the front.
    private var elements: [(id: MorphID, activity: Activity, stage: MorphStage)] {
        ([presentation] + beside).flatMap { presentation in
            presentation.morphSubject.map { subject in
                presentation.morphElements(anchors: anchors).map { ($0, subject.activity, subject.stage) }
            } ?? []
        }
    }
}

/// Reads the frame an element is drawn at. Inside the matched-geometry effect, so it sees the matched position.
private struct FrameReporter: View {
    let anchor: MorphAnchor

    var body: some View {
        // The hosting view fills the panel, so global coordinates are the panel's, top-left origin.
        GeometryReader { proxy in
            Color.clear.preference(key: MorphFramesKey.self, value: [MorphFrame(anchor: anchor, frame: proxy.frame(in: .global))])
        }
    }
}

/// A shared element in the style of `stage`, in a fixed frame from `MorphMetrics`. A change of
/// stage restyles it (size, radius, scale, colour) in the same transaction that moves it, so it
/// arrives in its new form.
struct SharedElement: View {
    let activity: Activity
    let role: MorphRole
    let stage: MorphStage
    @Environment(\.artwork) private var artwork
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let size = MorphMetrics.frame(role, activity, stage, openSize)
        element.frame(width: size.width, height: size.height)
            // The time left is read out on the open page. A cover, ring or symbol only repeats the
            // words beside it, and the closed island speaks as one phrase (`WingsAccessibility`).
            .accessibilityHidden(role != .remaining || stage != .expanded)
    }

    @ViewBuilder private var element: some View {
        switch (role, activity.content) {
        case (.artwork, .nowPlaying):
            let expanded = stage == .expanded
            CoverArt(radius: MorphMetrics.artworkRadius(stage, openSize))
                .shadow(color: tint.opacity(expanded ? 0.35 : 0), radius: expanded ? openSize.scale(10) : 0, y: expanded ? openSize.scale(3) : 0)
        case (.bars, .nowPlaying(let content)):
            VisualizerBars(isPlaying: content.isPlaying, color: accent ?? tint, tintEase: tintEase)
        case (.ring, .timer(let timer)):
            TimerRing(timer: timer, stage: stage)
        case (.remaining, .timer(let timer)):
            TimerRemaining(timer: timer, stage: stage)
        case (.symbol, .battery(let battery)):
            BatteryGlyph(battery: battery)
                .frame(width: MorphMetrics.size(.symbol, template: .battery, stage: .compact).width,
                       height: MorphMetrics.size(.symbol, template: .battery, stage: .compact).height)
                .scaleEffect(MorphMetrics.batteryScale(stage, openSize))
        case (.symbol, .generic(let generic)):
            // Drawn at the open island's size and scaled, so it grows instead of jumping between point sizes.
            Image(systemName: generic.symbol)
                .font(.system(size: MorphMetrics.symbolPointSize(.expanded, openSize), weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(LiltStyle.accent(generic.accent))
                .fixedSize()
                .scaleEffect(MorphMetrics.symbolPointSize(stage, openSize) / MorphMetrics.symbolPointSize(.expanded, openSize))
        case (.symbol, .liltlet(let page)):
            let hasFailed = if case .failed = page.status { true } else { false }
            Image(systemName: hasFailed ? "exclamationmark.triangle.fill" : stage == .compact ? page.live?.symbol ?? page.symbol : page.symbol)
                .font(.system(size: MorphMetrics.symbolPointSize(.expanded, openSize), weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hasFailed ? LiltStyle.timer : LiltletInk.accent(page.accent))
                .fixedSize()
                .scaleEffect(MorphMetrics.symbolPointSize(stage, openSize) / MorphMetrics.symbolPointSize(.expanded, openSize))
        case (.symbol, .agents(let board)):
            // Drawn at the open island's size and scaled too. At a size that moves, it would be drawn again for every frame.
            let full = MorphMetrics.size(.symbol, template: .agents, stage: .expanded, openSize: openSize).width
            let size = MorphMetrics.size(.symbol, template: .agents, stage: stage, openSize: openSize).width
            // While the turn plays on the open page, Pip is down there on its notes.
            let isAway = stage == .expanded && board.isPipAway(motion)
            AgentPip(session: board.front, size: full, isTiny: size <= 30, playback: board.playback)
                .fixedSize()
                .scaleEffect(size / full * (isAway ? 0.3 : 1))
                .opacity(isAway ? 0 : 1)
                .animation(motion?.reduceMotion == true ? nil : .snappy(duration: 0.28), value: isAway)
        case (.picture, .files(let work)):
            FileWorkPicture(work: work, isOpen: stage == .expanded)
        default:
            EmptyView()
        }
    }

    private var tint: Color { artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent }

    /// The bars take the new cover's tint on the same clock as the cover turning over.
    private var tintEase: TintEase {
        let motion = motion ?? MotionSystem()
        return motion.reduceMotion ? .fade(MotionSystem.artworkCrossFade) : .spring(motion.spring(.flip))
    }
}

struct TimerRing: View {
    let timer: TimerContent
    let stage: MorphStage
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let glyph = MorphMetrics.ringGlyph(.expanded, openSize)
        let color = accent ?? LiltStyle.tint(for: timer)
        // Ticks once a second only while a running timer is on screen, on the same beat as the time
        // left. Paused or finished, the ring draws its position once and schedules nothing. A tick
        // moves the arc by a fraction of a pixel, so it moves at once; only a change to the timer
        // itself, such as a minute added, slides it.
        Group {
            if let beat = timer.beat {
                TimelineView(.periodic(from: beat, by: 1)) { context in
                    ProgressRing(progress: timer.progress(at: context.date), color: color,
                                 lineWidth: MorphMetrics.ringLineWidth(stage, openSize), slidesWith: timer)
                }
            } else {
                ProgressRing(progress: timer.progress(at: .now), color: color,
                             lineWidth: MorphMetrics.ringLineWidth(stage, openSize), slidesWith: timer)
            }
        }
        .overlay(
            Image(systemName: timer.isFinished ? "checkmark" : timer.symbol)
                .font(.system(size: glyph, weight: .bold))
                .foregroundStyle(color)
                .fixedSize()
                .scaleEffect(MorphMetrics.ringGlyph(stage, openSize) / glyph)
        )
    }
}

/// The time left, drawn at the open island's size and scaled, so it grows smoothly. Its colour
/// cross-fades between the wings' orange and the open island's white. The second text is there
/// only while the two cross.
private struct TimerRemaining: View {
    let timer: TimerContent
    let stage: MorphStage
    @Environment(\.islandAccent) private var accent
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let expanded = stage == .expanded
        ZStack {
            // In the wings the time takes the ring's colour.
            TimerText(timer: timer, font: MorphMetrics.timerFont(.expanded, openSize))
                .foregroundStyle(expanded ? LiltStyle.primary : accent ?? LiltStyle.tint(for: timer))
                .id(expanded)
                .transition(.opacity)
        }
        // Laid out at full size so the scaled text is never truncated by its smaller frame.
        .fixedSize()
        .scaleEffect(MorphMetrics.timerPointSize(stage, openSize) / MorphMetrics.timerPointSize(.expanded, openSize))
    }
}

// MARK: - Fades and titles

/// While the Mac reduces motion, SwiftUI replaces every transition that may move something with a fade on
/// the surrounding animation, and its own timing is lost: an old page then stayed under the new one. This
/// one says that it moves nothing.
private struct LightFade: Transition {
    static let properties = TransitionProperties(hasMotion: false)
    let blur: CGFloat

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.blur(radius: phase.isIdentity ? 0 : blur).opacity(phase.isIdentity ? 1 : 0)
    }
}

extension AnyTransition {
    /// Content with no counterpart in the next presentation: it fades in as the silhouette starts
    /// moving and out ahead of a collapse, a little blurred (not at all with Reduce Motion). It is
    /// never scaled or moved, so it cannot smear.
    @MainActor static func islandFade(_ motion: MotionSystem) -> AnyTransition {
        .asymmetric(insertion: islandFadeIn(motion), removal: islandFadeOut(motion))
    }

    @MainActor private static func islandFadeIn(_ motion: MotionSystem) -> AnyTransition {
        let fade = motion.contentFade
        return lightFade(blur: fade.blur)
            .animation(.spring(response: fade.enter.response, dampingFraction: fade.enter.dampingRatio))
    }

    @MainActor private static func islandFadeOut(_ motion: MotionSystem) -> AnyTransition {
        let fade = motion.contentFade
        return lightFade(blur: fade.blur).animation(.easeOut(duration: fade.exit))
    }

    /// Text whose words changed in place: the old words leave quickly and the new ones start
    /// fading in a moment after (`MotionSystem.textReplace`), on their own short curves rather than
    /// the presentation's spring. The two overlap briefly but are never both fully drawn.
    @MainActor static func textReplace(_ motion: MotionSystem) -> AnyTransition {
        swap(motion.textReplace)
    }

    /// Replaced text that arrives at once (`TextUpdate.cut`): no fade in, but the words it
    /// replaces still leave on the swap's quick exit. SwiftUI takes a view's removal from the last
    /// update it was in, so every generation of a line keeps the same way out.
    @MainActor static func textCut(_ motion: MotionSystem) -> AnyTransition {
        .asymmetric(insertion: .identity, removal: swapOut(motion.textReplace))
    }

    /// One page body of the open island replacing another, on the same rule as replaced text
    /// (`MotionSystem.pageSwap`): the old page is all but gone before the new one is half in.
    @MainActor static func pageSwap(_ motion: MotionSystem) -> AnyTransition {
        swap(motion.pageSwap)
    }

    /// A shared element drawn by `MorphLayer` that has no counterpart in the next presentation.
    /// Arriving with a new page of the open island, it comes in with the page body; leaving one,
    /// it goes with it. Otherwise it fades like the rest of its presentation (`islandFade`).
    ///
    /// SwiftUI takes a removal from the last update the view was in, before the update that
    /// removes it, so the way out can depend only on where the element is: an element of the open
    /// island leaves on the page swap's quick exit, whether its page changed or the island closed.
    @MainActor static func morphElement(_ motion: MotionSystem, arrivesWithPage: Bool, open: Bool) -> AnyTransition {
        .asymmetric(insertion: arrivesWithPage ? swapIn(motion.pageSwap) : islandFadeIn(motion),
                    removal: open ? swapOut(motion.pageSwap) : islandFadeOut(motion))
    }

    @MainActor private static func swap(_ timing: ContentSwap) -> AnyTransition {
        .asymmetric(insertion: swapIn(timing), removal: swapOut(timing))
    }

    @MainActor private static func swapIn(_ timing: ContentSwap) -> AnyTransition {
        lightFade(blur: timing.blur).animation(.easeOut(duration: timing.enter).delay(timing.enterDelay))
    }

    @MainActor private static func swapOut(_ timing: ContentSwap) -> AnyTransition {
        lightFade(blur: timing.blur).animation(.easeOut(duration: timing.exit))
    }

    @MainActor private static func lightFade(blur: Double) -> AnyTransition {
        AnyTransition(LightFade(blur: blur))
    }
}

/// Content whose words can change in place: a line of a peek or an open page, or the open
/// island's header label. A change after a pause is a new view, so it replaces the old content
/// (`AnyTransition.textReplace`) instead of cross-fading into it on the presentation's spring.
/// Changes in a stream show at once (`TextChanges`): the first of them cuts short the swap still
/// running, and the rest change the words where they are, with no content transition. The
/// container keeps its identity, so it is what travels (`morphTitle`) and holds the line's place
/// in the layout; old and new are aligned as `alignment` says, so neither moves while they swap.
struct InPlaceSwap<Content: View>: View {
    let key: String
    let alignment: Alignment
    let content: Content
    @Environment(\.islandMotion) private var motion
    @LocalState private var record = InPlaceSwapRecord()

    init(key: String, alignment: Alignment = .topLeading, @ViewBuilder content: () -> Content) {
        self.key = key
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        let motion = motion ?? MotionSystem()
        // Decided as the change is laid out, in its own update, so the new generation and its
        // transition are already in place when SwiftUI inserts it.
        let changes = record.see(key, at: Date(), timing: motion.textReplace)
        ZStack(alignment: alignment) {
            content
                // Words changed in place within a stream switch at once, not cross-faded on the spring.
                .contentTransition(.identity)
                .id(changes.generation)
                .transition(changes.arrivesAtOnce ? .textCut(motion) : .textReplace(motion))
        }
    }
}

/// The key an `InPlaceSwap` last laid out and the changes it has seen. A reference, so the view
/// can record a change while it lays it out without a state update (and another render).
@MainActor
final class InPlaceSwapRecord {
    private var key: String?
    private(set) var changes = TextChanges()

    func see(_ key: String, at now: Date, timing: ContentSwap) -> TextChanges {
        if let shown = self.key, shown != key { changes.changed(at: now, timing: timing) }
        self.key = key
        return changes
    }
}

extension View {
    /// Marks an activity's title. Where the peek and the open island both show it, the two
    /// copies travel between their places while they cross-fade. They are aligned at their
    /// leading edges, so a new title replacing an old one in the same place does not slide.
    func morphTitle(_ activity: Activity) -> some View {
        modifier(MorphTitle(activity: activity))
    }
}

private struct MorphTitle: ViewModifier {
    let activity: Activity
    @Environment(\.morphNamespace) private var namespace
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        if let namespace, motion?.reduceMotion != true, MorphRole.titleTravels(for: activity.content.template) {
            content.matchedGeometryEffect(id: MorphID(activity: activity.id, role: .title), in: namespace,
                                          properties: .position, anchor: .leading)
        } else {
            content
        }
    }
}

// MARK: - Artwork

/// The cover on screen. A new track's cover turns over about the vertical axis on the `flip`
/// spring; changes involving the placeholder, and every change with Reduce Motion, cross-fade.
/// `CoverTurn` decides each change's transition when it starts, queues changes behind a fade to a
/// real cover, and never replaces a face still on screen. This view only applies its decisions.
struct CoverArt: View {
    let radius: CGFloat
    @Environment(\.artwork) private var artwork
    @Environment(\.islandMotion) private var motion
    @Environment(\.renderMeter) private var meter
    @LocalState private var turn: CoverTurn?
    /// When to wake and which faces to keep pinned; `CoverSchedule` decides, this view performs it.
    @LocalState private var schedule = CoverSchedule()
    /// Identifies this cover's pins in the artwork cache.
    @LocalState private var owner = UUID()

    var body: some View {
        let _ = meter?.coverBody()
        let face = artwork?.face ?? .placeholder
        // A stored turn keeps the cover already on screen. Falling back to the live face is only
        // for the first frame, before `onAppear` has recorded it. A track change otherwise paints
        // the new cover flat, then the turn starts and shows the old face again.
        let shown = CoverTurn.resolved(turn, liveFace: face)
        CoverTurnView(angle: shown.angle, fade0: shown.fadeTargets[0], fade1: shown.fadeTargets[1], radius: radius, turn: shown)
            .onChange(of: face) { old, new in advance(from: old, to: new) }
            .onAppear {
                if turn == nil {
                    var quiet = Transaction()
                    quiet.disablesAnimations = true
                    withTransaction(quiet) { turn = CoverTurn(resting: face) }
                }
                schedule.appeared(turn ?? CoverTurn(resting: face), at: Date())
                syncPins()
            }
            .onDisappear {
                schedule.disappeared()
                syncPins()
            }
            .task(id: CoverTaskKey(turn: turn, motion: motion ?? MotionSystem())) {
                // A new turn, or new motion settings, cancel this task and start another that sees
                // the current settings (`CoverTaskKey`). SwiftUI also cancels it when the view goes away, and `schedule` stops on its own once the view has disappeared, so
                // a sleeping task can never start a change or pin images after that. Each step runs
                // on the main actor with no suspension between the check and the action.
                while let turn {
                    switch schedule.step(turn, cancelled: Task.isCancelled, at: Date()) {
                    case .sleep(let until):
                        // Sleeping can end a moment early; the next step sleeps again if so.
                        try? await Task.sleep(for: .seconds(max(0.001, until.timeIntervalSinceNow)))
                    case .startPending:
                        wakeTurn()
                        return
                    case .released:
                        syncPins()
                        return
                    case .stop:
                        return
                    }
                }
            }
    }

    private func advance(from old: ArtworkHold.Face, to new: ArtworkHold.Face) {
        let motion = motion ?? MotionSystem()
        let now = Date()
        var next = turn ?? CoverTurn(resting: old)
        let outcome = next.change(to: new, reduceMotion: motion.reduceMotion, flip: motion.spring(.flip),
                                  fadeDuration: MotionSystem.artworkCrossFade, at: now)
        apply(next, outcome, at: now)
    }

    private func wakeTurn() {
        guard var next = turn else { return }
        let now = Date()
        let motion = motion ?? MotionSystem()
        guard let outcome = next.wake(at: now, reduceMotion: motion.reduceMotion, flip: motion.spring(.flip),
                                      fadeDuration: MotionSystem.artworkCrossFade) else { return }
        apply(next, outcome, at: now)
    }

    private func apply(_ next: CoverTurn, _ outcome: CoverTurn.Outcome, at now: Date) {
        // Pin before anything else can arrive, so the next image stored cannot evict these faces.
        schedule.changed(next, at: now)
        syncPins()
        // Animate with exactly the spring and fade length the turn stored when it started, which
        // is what `CoverTurn` predicts. A queued change moves nothing yet.
        switch outcome {
        case .fade:
            withAnimation(.easeInOut(duration: next.fadeDuration ?? MotionSystem.artworkCrossFade)) { turn = next }
        case .flip:
            let flip = next.flipSpring ?? (motion ?? MotionSystem()).spring(.flip)
            withAnimation(.spring(response: flip.response, dampingFraction: flip.dampingRatio)) { turn = next }
        case .queued:
            turn = next
        }
    }

    private func syncPins() {
        if schedule.isOnScreen {
            artwork?.pin(schedule.pinned, owner: owner)
        } else {
            artwork?.unpin(owner: owner)
        }
    }
}

/// Draws the cover at any point of a change: the card shows the face turning away until edge-on,
/// then the one turning in from the other edge; over it lie the frozen blend a fade started from
/// and the face fading in.
struct CoverTurnView: View, Animatable {
    var angle: Double
    var fade0: Double
    var fade1: Double
    var radius: CGFloat
    let turn: CoverTurn

    var animatableData: AnimatablePair<AnimatablePair<Double, AnimatablePair<Double, Double>>, CGFloat> {
        get { AnimatablePair(AnimatablePair(angle, AnimatablePair(fade0, fade1)), radius) }
        set {
            angle = newValue.first.first
            fade0 = newValue.first.second.first
            fade1 = newValue.first.second.second
            radius = newValue.second
        }
    }

    var body: some View {
        let shown = turn.card(at: angle)
        ZStack {
            card(shown.face)
                .rotation3DEffect(.degrees(shown.degrees), axis: (x: 0, y: 1, z: 0))
            ForEach(Array(turn.under.enumerated()), id: \.offset) { _, layer in
                card(layer.face).opacity(layer.opacity)
            }
            if let incoming = turn.incoming {
                card(incoming).opacity(turn.fadeFraction(at: turn.fadeChannel == 0 ? fade0 : fade1))
            }
        }
    }

    /// The card is the size it is given, and the face is laid over it. A picture that fills a square
    /// is larger than it unless it is square itself, and a flexible frame around it would grow to match.
    private func card(_ face: ArtworkHold.Face) -> some View {
        Color.clear
            .overlay { CoverFace(face: face) }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct CoverFace: View {
    let face: ArtworkHold.Face
    @Environment(\.artwork) private var artwork

    var body: some View {
        if case .artwork(let id) = face, let image = artwork?.image(id) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            GeometryReader { proxy in
                ZStack {
                    LinearGradient(colors: [Color(white: 0.28), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note")
                        .font(.system(size: proxy.size.width * 0.45, weight: .semibold))
                        .foregroundStyle(LiltStyle.secondary)
                }
            }
        }
    }
}
