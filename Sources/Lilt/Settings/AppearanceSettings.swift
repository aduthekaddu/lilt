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
                }
                Picker("Open size", selection: $preferences.openSizeName) {
                    Text("Compact").tag(OpenSize.compact.rawValue)
                    Text("Standard").tag(OpenSize.standard.rawValue)
                    Text("Large").tag(OpenSize.large.rawValue)
                }
                .pickerStyle(.segmented)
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
                ColorPicker("Color", selection: accentColor, supportsOpacity: false)
                    .disabled(preferences.accentMode != AccentMode.fixed.rawValue)
                Toggle("Ambient rim glow", isOn: $preferences.ambientGlow)
                Toggle("Bottom progress hairline", isOn: $preferences.ambientProgress)
            } footer: {
                Text("The accent colors the music bars, progress bars, timer ring, rim glow, and closed-notch progress hairline.")
                    .foregroundStyle(.secondary)
            }
            Section("Preview") {
                AppearancePreview(surface: preferences.surface, accent: preferences.fixedAccent.map { LiltStyle.accent($0) },
                                  ambientGlow: preferences.ambientGlow, ambientProgress: preferences.ambientProgress,
                                  openSize: preferences.openSize)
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
    let ambientProgress: Bool
    let openSize: OpenSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let coverTint = Color(red: 0.98, green: 0.45, blue: 0.56)

    var body: some View {
        let notch = NotchMetrics(width: 64, height: 12, hasNotch: true)
        let geometry = IslandGeometry(width: openSize.scale(176), height: openSize.scale(80), topRadius: 5, bottomRadius: 18, shadow: 1)
        let tint = accent ?? Self.coverTint
        ZStack(alignment: .top) {
            wallpaper
            IslandSurface(geometry: geometry, notchHeight: notch.height, glass: surface == .glass && !reduceTransparency,
                          glassMounted: true, open: true, dormant: false, highContrast: false,
                          ambientTint: ambientGlow ? tint : nil)
            if ambientProgress {
                IslandBottomEdge(geometry, inset: 1.0)
                    .trim(from: 0, to: 0.62)
                    .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .mask(IslandShape(geometry))
            }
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

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.32, green: 0.36, blue: 0.62), Color(red: 0.62, green: 0.4, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 1, green: 0.85, blue: 0.5)).frame(width: 70).offset(x: -70, y: 30)
            Circle().fill(Color(red: 0.45, green: 0.85, blue: 0.95)).frame(width: 54).offset(x: 80, y: -6)
            Capsule().fill(Color.white.opacity(0.85)).frame(width: 120, height: 10).offset(x: 10, y: 44)
        }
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
