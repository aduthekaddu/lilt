import LiltCore
import SwiftUI

/// The island: one animated silhouette, with content revealed through it.
struct IslandRootView: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void
    /// Shared elements are matched within this namespace as they travel between presentations.
    @Namespace private var morph

    var body: some View {
        let geometry = state.geometry
        let shape = IslandShape(geometry)
        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .shadow(color: .black.opacity(0.45 * geometry.shadow), radius: 20 * geometry.shadow, x: 0, y: 9 * geometry.shadow)
                // With Increase Contrast, a faint outline keeps the island legible over dark content.
                .overlay(shape.stroke(Color.white.opacity(state.highContrast && state.presentation.kind != .dormant ? 0.28 : 0), lineWidth: 1))
            IslandContentView(state: state, send: send)
                .environment(\.morphNamespace, morph)
                .environment(\.reportsMorphFrames, state.reportsMorphFrames)
                .frame(width: state.contentSize.width, height: state.contentSize.height, alignment: .top)
                .frame(maxWidth: .infinity, alignment: .top)
                .mask(shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(MorphFrameRecorder(state: state))
        .opacity(geometry.opacity)
        .environment(\.colorScheme, .dark)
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
        let sources = state.renderMorphSources(presentation)
        ZStack(alignment: .top) {
            if let wings = presentation.wings {
                // With Reduce Motion nothing travels, so the peek is its own view and cross-fades.
                ActivityWings(activity: wings.activity, notch: notch, peeking: wings.peeking)
                    .id("activity.\(wings.activity.id)" + (motion.reduceMotion && wings.peeking ? ".peek" : ""))
                    .transition(.islandFade(motion))
            }
            if case .hud(let hud) = presentation {
                HUDView(hud: hud, notch: notch)
                    .id("hud.\(hud.kind)")
                    .transition(.islandFade(motion))
            }
            if case .expanded(let page, let activity) = presentation {
                // One identity for the whole time it is open; ExpandedView fades page bodies itself.
                ExpandedView(page: page, activity: activity, notch: notch, send: send)
                    .id("expanded")
                    .transition(.islandFade(motion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.morphSources, sources)
        .overlayPreferenceValue(MorphAnchorsKey.self) { anchors in
            MorphLayer(presentation: presentation, anchors: anchors, motion: motion)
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
    /// Records that `presentation` is being laid out and returns the sources for this layout.
    func renderMorphSources(_ presentation: Presentation) -> MorphSources {
        morphSources.rendered(presentation, at: Date(), removal: motion.contentFade.exit)
        return morphSources
    }
}
