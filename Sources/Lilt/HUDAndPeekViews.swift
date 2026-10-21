import LiltCore
import SwiftUI

struct HUDView: View {
    let hud: HUDState
    let notch: NotchMetrics
    @Environment(\.islandMotion) private var motion

    private var symbol: String {
        switch hud.kind {
        case .volume:
            if hud.isMuted || hud.level == 0 { return "speaker.slash.fill" }
            return hud.level < 0.34 ? "speaker.wave.1.fill" : hud.level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness:
            return hud.level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboardBrightness:
            return hud.level < 0.5 ? "light.min" : "light.max"
        }
    }

    var body: some View {
        WingRow(notch: notch, wing: IslandLayout.hudWing) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, alignment: .leading)
        } trailing: {
            LevelBar(level: hud.isMuted ? 0 : hud.level)
                .frame(width: IslandLayout.hudWing - LiltStyle.wingPadding - 14, height: 5)
                .animation(motion.map { Animation.spring(response: $0.spring(.hud).response, dampingFraction: 0.86) } ?? .default, value: hud.level)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("\(hud.kind.rawValue) \(Int((hud.level * 100).rounded())) percent"))
    }
}

struct LevelBar: View {
    let level: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LiltStyle.track)
                Capsule().fill(LiltStyle.primary).frame(width: max(proxy.size.height, proxy.size.width * level))
                    .opacity(level > 0 ? 1 : 0)
            }
        }
    }
}

/// A brief, taller look at an activity that just changed: the compact wings stay, and one
/// line of detail appears below the notch.
struct PeekView: View {
    let activity: Activity
    let notch: NotchMetrics
    @Environment(\.artwork) private var artwork

    var body: some View {
        VStack(spacing: 0) {
            WingRow(notch: notch, wing: IslandLayout.peekWing) {
                PeekLeading(activity: activity)
            } trailing: {
                CompactTrailing(activity: activity)
            }
            VStack(spacing: 1) {
                Text(lines.0)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LiltStyle.primary)
                if let second = lines.1 {
                    Text(second)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 26)
            .frame(width: notch.width + 2 * IslandLayout.peekWing, height: 44)
        }
        .accessibilityElement(children: .combine)
    }

    private var lines: (String, String?) {
        switch activity.content {
        case .nowPlaying(let c): (c.title, c.artist.isEmpty ? nil : c.artist)
        case .timer(let t): t.isFinished ? ("\(t.label) is done", "Timer finished") : (t.label, "Timer")
        case .battery(let b):
            switch b.event {
            case .chargingStarted: ("Charging", b.minutesRemaining.map { "\(Self.duration($0)) until full" } ?? "\(Int((b.level * 100).rounded()))%")
            case .chargingStopped: ("On battery", "\(Int((b.level * 100).rounded()))% remaining")
            case .full: ("Fully charged", nil)
            case .low, .critical: ("Low battery", "\(Int((b.level * 100).rounded()))% remaining")
            case .lowPowerOn: ("Low Power Mode", "On")
            }
        case .generic(let g): (g.title, g.subtitle)
        case .shelf(let s): ("\(s.items.count) on the shelf", s.items.last?.name)
        }
    }

    private static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

struct PeekLeading: View {
    let activity: Activity
    @Environment(\.artwork) private var artwork

    var body: some View {
        if case .nowPlaying(let content) = activity.content {
            ArtworkThumb(image: artwork?.image(content.artworkID), size: 22, radius: 6)
        } else {
            CompactLeading(activity: activity)
        }
    }
}

private struct IslandMotionKey: EnvironmentKey {
    static let defaultValue: MotionSystem? = nil
}

extension EnvironmentValues {
    var islandMotion: MotionSystem? {
        get { self[IslandMotionKey.self] }
        set { self[IslandMotionKey.self] = newValue }
    }
}
