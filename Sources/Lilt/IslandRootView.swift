import LiltCore
import SwiftUI

/// The island: one animated silhouette, with content revealed through it.
struct IslandRootView: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void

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
                .frame(width: state.contentSize.width, height: state.contentSize.height, alignment: .top)
                .frame(maxWidth: .infinity, alignment: .top)
                .mask(shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(geometry.opacity)
        .environment(\.colorScheme, .dark)
    }
}

/// Picks the content for the current presentation and gives each a stable identity, so
/// updates inside a template animate in place while template changes cross-fade.
struct IslandContentView: View {
    let state: IslandViewState
    let send: (IslandEvent) -> Void

    var body: some View {
        let notch = state.notch
        ZStack(alignment: .top) {
            switch state.presentation {
            case .hidden, .dormant:
                Color.clear.frame(width: 1, height: 1)
            case .compact(let primary, _):
                CompactView(activity: primary, notch: notch, wing: IslandLayout.wing(for: primary.content.template))
                    .id("compact.\(primary.id)")
                    .transition(.islandContent(state.motion))
            case .hud(let hud):
                HUDView(hud: hud, notch: notch)
                    .id("hud.\(hud.kind)")
                    .transition(.islandContent(state.motion))
            case .peek(let activity):
                PeekView(activity: activity, notch: notch)
                    .id("peek.\(activity.id)")
                    .transition(.islandContent(state.motion))
            case .expanded(let page, let activity):
                // One identity for the whole time it is open; ExpandedView cross-fades page bodies itself.
                ExpandedView(page: page, activity: activity, notch: notch, send: send)
                    .id("expanded")
                    .transition(.islandContent(state.motion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Content enters just after the silhouette starts moving (blur, fade and a small scale from
/// the top), and leaves quickly at the start of a collapse so text never rides the shape.
private struct BlurFade: ViewModifier {
    let blur: CGFloat
    let opacity: Double
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .opacity(opacity)
            .scaleEffect(scale, anchor: .top)
    }
}

extension AnyTransition {
    @MainActor static func islandContent(_ motion: MotionSystem) -> AnyTransition {
        let spring = motion.spring(.content)
        let reduce = motion.reduceMotion
        let insertion = AnyTransition.modifier(
            active: BlurFade(blur: reduce ? 0 : 6, opacity: 0, scale: reduce ? 1 : 0.94),
            identity: BlurFade(blur: 0, opacity: 1, scale: 1)
        ).animation(.spring(response: spring.response, dampingFraction: 1).delay(reduce ? 0 : 0.045))
        let removal = AnyTransition.modifier(
            active: BlurFade(blur: reduce ? 0 : 4, opacity: 0, scale: reduce ? 1 : 0.97),
            identity: BlurFade(blur: 0, opacity: 1, scale: 1)
        ).animation(.easeOut(duration: 0.12))
        return .asymmetric(insertion: insertion, removal: removal)
    }
}
