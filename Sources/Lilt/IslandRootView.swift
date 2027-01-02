import LiltCore
import SwiftUI

/// The island: one animated silhouette, with content revealed through it.
struct IslandRootView: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void
    /// Shared elements are matched within this namespace as they travel between presentations.
    @Namespace private var morph
    @Environment(\.artwork) private var artwork
    @Environment(\.companion) private var companion

    private var ambientTint: Color? {
        guard state.ambientGlow else { return nil }
        if case .hud(let hud) = state.presentation {
            if hud.isMuted { return LiltStyle.warning }
            if hud.kind == .keyboardBrightness, hud.level > 0 { return LiltStyle.keyboardGlow }
        }
        let activity: Activity? = switch state.presentation {
        case .expanded(_, let activity, _): activity
        case .peek(let activity, _, _), .compact(let activity, _, _): activity
        case .hidden, .dormant, .hud: nil
        }
        guard let activity else {
            return state.accent.map { LiltStyle.accent($0) } ?? companion.map { LiltStyle.accent($0.skin.glowColor) } ?? LiltStyle.defaultAccent
        }
        return tint(of: activity)
    }

    /// The user's accent, or the colour the activity has of its own.
    private func tint(of activity: Activity) -> Color {
        if let fixed = state.accent { return LiltStyle.accent(fixed) }
        switch activity.content {
        case .nowPlaying:
            return artwork.flatMap { $0.tint(of: $0.face) } ?? LiltStyle.defaultAccent
        case .timer(let timer):
            return LiltStyle.tint(for: timer)
        case .battery(let battery):
            return BatteryGlyph.color(for: battery)
        case .generic(let generic):
            return LiltStyle.accent(generic.accent)
        case .agents(let board):
            return LiltStyle.accent(board.focus.agent.tint)
        case .shelf, .clipboard, .vitals:
            return LiltStyle.defaultAccent
        case .files(let work):
            return FilePictures.shared[work.activityID]?.tint ?? LiltStyle.defaultAccent
        }
    }

    var body: some View {
        let geometry = state.geometry
        let shape = IslandShape(geometry)
        let kind = state.presentation.kind
        ZStack(alignment: .top) {
            // Under the island, so bubbles on their way out or in are hidden by the wing they come from.
            BubbleLayer(state: state, send: send)
            IslandSurface(geometry: geometry, notchHeight: state.notch.height, glass: state.usesGlass,
                          glassMounted: state.glassMounted, open: kind == .expanded, dormant: kind == .dormant,
                          highContrast: state.highContrast, ambientTint: ambientTint, peeking: kind == .peek)
            if state.showsProgressLine, case .compact(let activity, _, _) = state.presentation, let line = activity.content.progressLine {
                ClosedProgressLine(line: line, geometry: geometry, tint: tint(of: activity))
                    .transition(.asymmetric(insertion: .identity, removal: .islandFade(state.motion)))
            }
            IslandContentView(state: state, send: send)
                .environment(\.morphNamespace, morph)
                .environment(\.reportsMorphFrames, state.reportsMorphFrames)
                .frame(width: state.contentSize.width, height: state.contentSize.height, alignment: .top)
                // What two fingers push away goes a little into the distance.
                .opacity(1 + min(0, state.pull) / 60)
                .frame(maxWidth: .infinity, alignment: .top)
                .mask(shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(alignment: .top) {
            // An extra element, only while closed, so an accessibility press can open the island
            // without replacing the wings, the peek action or the open page's own controls.
            if kind != .expanded {
                Color.clear
                    .frame(width: geometry.width, height: geometry.height)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Lilt")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { send(.accessibilityPress) }
            }
        }
        .modifier(MorphFrameRecorder(state: state))
        .opacity(geometry.opacity)
        .environment(\.colorScheme, .dark)
    }
}

/// The bubbles of the second activity, on the right, and the third, on the left. They are always there,
/// waiting behind their wing while no activity needs them, so they come out and go back on the
/// silhouette's spring. With Reduce Motion nothing travels: each is there only while needed, and fades in place.
///
/// A view of its own, so it renders in the spring's transaction only. The root view also renders
/// for `contentSize`, which changes without animation and would take the bubbles' content with it.
private struct BubbleLayer: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void

    var body: some View {
        let geometry = state.geometry
        let bubble = geometry.bubble
        let leftBubble = geometry.leftBubble
        ZStack(alignment: .top) {
            if !state.motion.reduceMotion || leftBubble != nil {
                ActivityBubble(activity: state.presentation.leftBubble, notch: state.notch,
                               geometry: leftBubble ?? .tuckedLeft(behind: geometry, notch: state.notch),
                               highContrast: state.highContrast) { send(.clickedLeftBubble) }
                    .transition(.opacity)
            }
            if !state.motion.reduceMotion || bubble != nil {
                ActivityBubble(activity: state.presentation.bubble, notch: state.notch,
                               geometry: bubble ?? .tucked(behind: geometry, notch: state.notch),
                               highContrast: state.highContrast) { send(.clickedBubble) }
                    .transition(.opacity)
            }
        }
    }
}

/// Picks the content for the current presentation. Each presentation is laid out once at its
/// final size and fades lightly in or out; the elements it shares with the previous one are
/// drawn by `MorphLayer` and travel instead (see Morph.swift). Compact and peek are one view,
/// so a peek keeps the wings already on screen.
struct IslandContentView: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void

    var body: some View {
        let notch = state.notch
        let motion = state.motion
        let presentation = state.presentation
        // This body runs for exactly the presentations SwiftUI renders, in their transactions, and
        // lays out their anchors in the same update, so the source table never names an anchor
        // that did not mount (see `MorphSources`).
        let slide = state.slide
        let beside = slide?.beside.map { Presentation.expanded(page: $0.page, activity: $0.activity, secondary: $0.secondary) } ?? []
        let sources = state.renderMorphSources(presentation, beside: beside)
        let swapsPage = state.renderSwapsPage(presentation)
        ZStack(alignment: .top) {
            if let wings = presentation.wings {
                // With Reduce Motion nothing travels, so the peek is its own view and cross-fades.
                ActivityWings(activity: wings.activity, notch: notch, peeking: wings.peeking, hovered: state.hover == .inside) {
                    send(.dismissPeek)
                }
                    .id("activity.\(wings.activity.id)" + (motion.reduceMotion && wings.peeking ? ".peek" : ""))
                    .transition(.islandFade(motion))
            }
            if case .hud(let hud) = presentation {
                HUDView(hud: hud, notch: notch)
                    .id("hud.\(hud.kind)")
                    .transition(.islandFade(motion))
            }
            if case .expanded(let page, let activity, let secondary) = presentation {
                // One identity for the whole time it is open; ExpandedView fades page bodies itself.
                ExpandedView(page: page, activity: activity, secondary: secondary, canShowDuo: state.canShowDuo,
                             slide: slide, hud: state.openHUD, alert: state.headerAlert, notch: notch, send: send)
                    .id("expanded")
                    .transition(.islandFade(motion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.morphSources, sources)
        .environment(\.agentSlide, state.agentSlide)
        .overlayPreferenceValue(MorphAnchorsKey.self) { anchors in
            MorphLayer(presentation: presentation, beside: beside, anchors: anchors, motion: motion, swapsPage: swapsPage, agentsSlide: state.agentSlide != nil)
                .allowsHitTesting(false)
        }
    }
}

/// Keeps the frames the morph layer draws at, for the debug interface's `morph` field. Only
/// attached while the debug interface is on, so it costs nothing otherwise.
struct MorphFrameRecorder: ViewModifier {
    let state: IslandViewState

    func body(content: Content) -> some View {
        if state.reportsMorphFrames {
            content.onPreferenceChange(MorphFramesKey.self) { frames in
                MainActor.assumeIsolated { state.morphFrames = frames }
            }
        } else {
            content
        }
    }
}

extension IslandViewState {
    /// Records that `presentation` is being laid out, with the pages sliding beside it, and returns the
    /// sources for this layout.
    func renderMorphSources(_ presentation: Presentation, beside: [Presentation]) -> MorphSources {
        // An outgoing anchor stays the source until the slowest way out has finished: a light
        // fade's or a page swap's.
        morphSources.rendered(presentation, beside: beside, at: Date(), removal: max(motion.contentFade.exit, motion.pageSwap.exit))
        return morphSources
    }

    /// Records that `presentation` is being laid out and returns whether, against the one laid out
    /// before it, it changed the open island's page. Laying the same presentation out again keeps
    /// the answer, so a second pass in the same change cannot lose it.
    func renderSwapsPage(_ presentation: Presentation) -> Bool {
        if presentation != laidOut {
            laidOutSwapsPage = Presentation.swapsPage(from: laidOut, to: presentation)
            laidOut = presentation
        }
        return laidOutSwapsPage
    }
}
