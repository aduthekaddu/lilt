import AppKit
import LiltCore
import SwiftUI

struct AppearanceSettings: View {
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                // Glass needs macOS 26; before that, black is the only surface and there is nothing to choose.
                if SurfaceStyle.glassAvailable {
                    Picker("Surface", selection: $preferences.surfaceStyle) {
                        Text("Black").tag(SurfaceStyle.black.rawValue)
                        Text("Glass").tag(SurfaceStyle.glass.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .item(.surfaceStyle)
                }
                Picker("Open size", selection: $preferences.openSizeName) {
                    Text("Compact").tag(OpenSize.compact.rawValue)
                    Text("Standard").tag(OpenSize.standard.rawValue)
                    Text("Large").tag(OpenSize.large.rawValue)
                }
                .pickerStyle(.segmented)
                .item(.openSize)
            } footer: {
                if SurfaceStyle.glassAvailable {
                    Text("Glass shows only while the island is open. Beside the notch it stays black, and so does the closed island.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Accent", selection: $preferences.accentMode) {
                    Text("Match the artwork").tag(AccentMode.artwork.rawValue)
                    Text("Fixed color").tag(AccentMode.fixed.rawValue)
                }
                .item(.accentMode)
                ColorPicker("Color", selection: accentColor, supportsOpacity: false)
                    .disabled(preferences.accentMode != AccentMode.fixed.rawValue)
                    .item(.accentColor)
                Toggle("Ambient rim glow", isOn: $preferences.ambientGlow).item(.ambientGlow)
                Toggle("Progress line on the closed island", isOn: $preferences.progressLine).item(.progressLine)
            } footer: {
                Text("The accent colors the music bars, the progress bars, the timer ring, and the subtle edge glow. The progress line shows how far a song or a timer has come. It rests in Low Power Mode.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Menu bar backdrop", selection: $preferences.menuBarBackdrop) {
                    Text("Off").tag(MenuBarBackdropStyle.off.rawValue)
                    Text("Black").tag(MenuBarBackdropStyle.black.rawValue)
                    Text("Tinted").tag(MenuBarBackdropStyle.tinted.rawValue)
                }
                .pickerStyle(.segmented)
                .item(.menuBarBackdrop)
                Toggle("Round top screen corners", isOn: $preferences.menuBarRoundedCorners)
                    .disabled(!preferences.menuBarBackdropStyle.isEnabled)
                    .item(.menuBarRoundedCorners)
            } footer: {
                Text("Fills the strip behind the menu bar so the hardware notch blends into the top edge. Stays below menu bar icons and hides in fullscreen apps.")
                    .foregroundStyle(.secondary)
            }
            Section("Preview") {
                AppearancePreview(
                    surface: preferences.surface,
                    accent: preferences.fixedAccent.map { LiltStyle.accent($0) },
                    ambientGlow: preferences.ambientGlow,
                    openSize: preferences.openSize,
                    backdropStyle: preferences.menuBarBackdropStyle,
                    backdropRoundedCorners: preferences.menuBarRoundedCorners,
                    backdropAccent: preferences.fixedAccent
                )
                    .frame(height: 124)
                    .padding(.vertical, 4)
            }
        }
    }

    /// The fixed accent, stored as hex. Colours from the picker are converted to sRGB first.
    private var accentColor: Binding<Color> {
        Binding {
            LiltStyle.accent(ActivityColor(hex: preferences.accentHex))
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let hex = ActivityColor(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent)).hex
            if hex != preferences.accentHex { preferences.accentHex = hex }
        }
    }
}

/// A miniature open island in the chosen surface, accent and size, over a busy wallpaper so
/// glass reads as glass. It draws with the island's own `IslandSurface`, and never animates.
private struct AppearancePreview: View {
    let surface: SurfaceStyle
    /// The fixed accent, or nil to show a tint as if taken from the cover.
    let accent: Color?
    let ambientGlow: Bool
    let openSize: OpenSize
    let backdropStyle: MenuBarBackdropStyle
    let backdropRoundedCorners: Bool
    let backdropAccent: ActivityColor?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let coverTint = Color(red: 0.98, green: 0.45, blue: 0.56)
    private static let coverAccent = ActivityColor(red: 0.98, green: 0.45, blue: 0.56)

    var body: some View {
        let notch = NotchMetrics(width: 64, height: 12, hasNotch: true)
        let geometry = IslandGeometry(width: openSize.scale(176), height: openSize.scale(80), topRadius: 5, bottomRadius: 18, shadow: 1)
        let tint = accent ?? Self.coverTint
        ZStack(alignment: .top) {
            PreviewWallpaper()
            if backdropStyle.isEnabled {
                let rgb = MenuBarBackdropPlan.fillColor(style: backdropStyle, accent: backdropAccent ?? Self.coverAccent)
                GeometryReader { proxy in
                    MenuBarBackdropPath.swiftUIPath(
                        width: proxy.size.width,
                        barHeight: notch.height,
                        cornerRadius: backdropRoundedCorners ? 7 : 0
                    )
                    .fill(Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
                }
            }
            IslandSurface(geometry: geometry, notchHeight: notch.height, glass: surface == .glass && !reduceTransparency,
                          glassMounted: true, open: true, dormant: false, highContrast: false,
                          ambientTint: ambientGlow ? tint : nil)
            content(tint: tint)
                .padding(.top, notch.height + 6)
                .padding(.horizontal, 14)
                .frame(width: geometry.width, height: geometry.height, alignment: .top)
            // The hardware notch.
            Rectangle().fill(Color.black).frame(width: notch.width, height: notch.height)
        }
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(Text("Preview of the open island"))
        .accessibilityAddTraits(.isImage)
    }

    private func content(tint: Color) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LinearGradient(colors: [Self.coverTint, Color(red: 0.42, green: 0.2, blue: 0.5)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Song Title").font(.system(size: 9, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                    Text("Artist").font(.system(size: 8, weight: .medium)).foregroundStyle(LiltStyle.secondary)
                }
                Spacer(minLength: 4)
                HStack(spacing: 1.5) {
                    ForEach([5.0, 9, 6, 8], id: \.self) { height in
                        Capsule().fill(tint).frame(width: 2, height: height)
                    }
                }
            }
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LiltStyle.track)
                        Capsule().fill(tint).frame(width: proxy.size.width * 0.6)
                    }
                }
                .frame(height: 3)
                ProgressRing(progress: 0.7, color: tint, lineWidth: 2).frame(width: 12, height: 12)
            }
        }
        .lineLimit(1)
    }
}

/// What is behind an island in a preview, with enough on it for glass to show that it is glass.
struct PreviewWallpaper: View {
    var hasShapes = true

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.32, green: 0.36, blue: 0.62), Color(red: 0.62, green: 0.4, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if hasShapes {
                Circle().fill(Color(red: 1, green: 0.85, blue: 0.5)).frame(width: 70).offset(x: -70, y: 30)
                Circle().fill(Color(red: 0.45, green: 0.85, blue: 0.95)).frame(width: 54).offset(x: 80, y: -6)
                Capsule().fill(Color.white.opacity(0.85)).frame(width: 120, height: 10).offset(x: 10, y: 44)
            }
        }
    }
}
