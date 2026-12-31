import LiltCore
import SwiftUI

/// What the open island is made of. Closed shapes are always black.
enum SurfaceStyle: String, CaseIterable {
    case black, glass

    /// Liquid Glass needs macOS 26.
    static var glassAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
}

/// Where the accent comes from: the cover on screen (Now Playing's tint, as before), or one
/// colour the user picked for the bars, progress and the timer ring.
enum AccentMode: String, CaseIterable {
    case artwork, fixed
}

private struct IslandAccentKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

private struct OpenSizeKey: EnvironmentKey {
    static let defaultValue = OpenSize.standard
}

private struct AgentSlideKey: EnvironmentKey {
    static let defaultValue: AgentSlide? = nil
}

private struct IslandPinnedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The user's fixed accent, or nil to follow the artwork and each element's own colour.
    var islandAccent: Color? {
        get { self[IslandAccentKey.self] }
        set { self[IslandAccentKey.self] = newValue }
    }

    var islandOpenSize: OpenSize {
        get { self[OpenSizeKey.self] }
        set { self[OpenSizeKey.self] = newValue }
    }

    /// The agents sliding through their page, or nil at rest.
    var agentSlide: AgentSlide? {
        get { self[AgentSlideKey.self] }
        set { self[AgentSlideKey.self] = newValue }
    }

    var islandPinned: Bool {
        get { self[IslandPinnedKey.self] }
        set { self[IslandPinnedKey.self] = newValue }
    }
}

// MARK: - Glass

/// The island's fill. Black is one opaque shape. Glass lays three things in the island's shape,
/// bottom to top: Liquid Glass, then black that is solid down to the notch's lower edge and fades
/// toward the bottom while open, then the content. The glass sits in a parent that always exists
/// on a glass island and is clipped to the animated silhouette, so glass created at its open size,
/// or shrinking from it, never shows outside the shape. It is mounted as opening starts and removed
/// once a close has settled, under black that is solid again by then; closed, there is no glass
/// view at all, so a closed glass island costs what a black one does.
struct IslandSurface: View {
    let geometry: IslandGeometry
    let notchHeight: Double
    /// Glass is the chosen style and allowed (macOS 26, Reduce Transparency off).
    let glass: Bool
    /// Whether the glass view exists: from the start of opening until the close has settled.
    let glassMounted: Bool
    /// The island is open, so the black over the glass fades.
    let open: Bool
    let dormant: Bool
    let highContrast: Bool
    /// Subtle activity-tinted specular rim and inner bottom aura, seen when open or peeking. Nil disables glow. They
    /// are there all the time, since one that comes as the island opens lacks the speed the outline already has.
    var ambientTint: Color? = nil
    var peeking: Bool = false

    var body: some View {
        let shape = IslandShape(geometry)
        let mounted = glass && glassMounted
        let glassShows = glass && open
        let shadow = mounted ? 0 : geometry.shadow
        let glow = highContrast ? nil : ambientTint
        ZStack(alignment: .top) {
            if glass {
                ZStack {
                    if mounted {
                        GlassBackdrop(shape: shape)
                            .transition(.identity)
                    }
                }
                // Fills the same rectangle as the black, so the clip and the shape agree.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            Group {
                if glass {
                    shape.fill(Color.black)
                        .mask {
                            GlassFade(amount: glassShows ? 1 : 0, height: geometry.height, solid: notchHeight,
                                      floor: highContrast ? 0.55 : Self.glassFloor)
                        }
                } else {
                    shape.fill(Color.black)
                }
            }
            .overlay {
                if let glow { Glow(tint: glow, seen: shape).opacity(open ? 0.11 : 0) }
            }
            .shadow(color: .black.opacity(0.45 * shadow), radius: 20 * shadow, x: 0, y: 9 * shadow)
            // With Increase Contrast, a faint outline keeps the island legible over dark content;
            // on glass, keep the subtle white specular rim even when activity glow is also active.
            .overlay {
                if highContrast {
                    shape.stroke(Color.white.opacity(dormant ? 0 : 0.28), lineWidth: 1)
                } else {
                    ZStack {
                        if glass {
                            shape.stroke(Color.white.opacity(glassShows ? 0.13 : 0), lineWidth: 1)
                        }
                        if let glow { Glow(tint: glow, seen: shape.stroke(lineWidth: 1)).opacity(open ? 0.34 : peeking ? 0.24 : 0) }
                    }
                }
            }
        }
    }

    /// The black left over the glass at the bottom. It keeps white text legible on light
    /// wallpapers, and keeps every pixel of the open island opaque enough for the window server
    /// to route clicks to it rather than through it.
    static let glassFloor = 0.3
}

/// The activity's colour, growing towards the bottom, where `seen` lets it through. It is painted once and the
/// moving shape only uncovers it. A shape filled with a gradient is painted anew for every frame of a spring,
/// which doubled what opening the island costs.
private struct Glow<Seen: View>: View {
    let tint: Color
    let seen: Seen

    var body: some View {
        LinearGradient(colors: [.clear, tint], startPoint: .top, endPoint: .bottom)
            .mask { seen }
            .allowsHitTesting(false)
    }
}

/// Liquid Glass in the island's shape, where the system supports it.
private struct GlassBackdrop: View {
    let shape: IslandShape

    var body: some View {
        if #available(macOS 26, *) {
            GlassSurface(shape: shape)
        }
    }
}

/// Animatable, so the glass follows the silhouette's spring frame by frame instead of taking
/// its final shape at once.
@available(macOS 26, *)
private struct GlassSurface: View, Animatable {
    var shape: IslandShape

    var animatableData: IslandShape.AnimatableData {
        get { shape.animatableData }
        set { shape.animatableData = newValue }
    }

    var body: some View {
        Color.clear
            .glassEffect(.regular, in: shape)
            .clipShape(shape)
    }
}

/// The alpha of the black over the glass: opaque down to `solid` (the notch's height), then
/// fading to `floor` at the island's bottom edge as `amount` goes from 0 (all black) to 1.
/// Both animate, so opening fades the black into glass on the silhouette's own spring and
/// closing brings it back before the glass is gone.
private struct GlassFade: View, Animatable {
    var amount: Double
    var height: Double
    let solid: Double
    let floor: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(amount, height) }
        set {
            amount = newValue.first
            height = newValue.second
        }
    }

    var body: some View {
        let bottom = 1 - min(1, max(0, amount)) * (1 - floor)
        VStack(spacing: 0) {
            Color.black.frame(height: solid)
            LinearGradient(colors: [.black, .black.opacity(bottom)], startPoint: .top, endPoint: .bottom)
                .frame(height: max(0, height - solid))
            Color.black.opacity(bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
