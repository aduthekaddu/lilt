import LiltCore
import SwiftUI

struct HUDView: View {
    let hud: HUDState
    let notch: NotchMetrics
    @Environment(\.islandMotion) private var motion
    /// Signed stretch of the level bar, in points (see `HUDStretch`).
    @LocalState private var reach: CGFloat = 0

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

    /// The level the bar shows: a muted volume shows an empty bar whatever its level.
    private var shownLevel: Double { hud.isMuted ? 0 : hud.level }

    /// What VoiceOver reads, matching the bar: "volume muted" rather than the level under the mute.
    private var spokenValue: String {
        hud.isMuted ? "\(hud.kind.rawValue) muted" : "\(hud.kind.rawValue) \(Int((shownLevel * 100).rounded())) percent"
    }

    var body: some View {
        WingRow(notch: notch, wing: IslandLayout.hudWing) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, alignment: .leading)
        } trailing: {
            LevelBar(level: shownLevel)
                // The bar keeps its far end and reaches past the pressed one.
                .frame(width: Self.barWidth + abs(reach), height: 5)
                .offset(x: reach / 2)
                .frame(width: Self.barWidth, height: 5)
                .animation(motion.map { Animation.spring(response: $0.spring(.hud).response, dampingFraction: 0.86) } ?? .default, value: hud.level)
        }
        .onAppear { if let stretch = hud.stretch { stretchBar(stretch) } }
        .onChange(of: hud.stretch) { _, stretch in
            if let stretch { stretchBar(stretch) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(spokenValue))
    }

    private static let barWidth = IslandLayout.hudWing - LiltStyle.wingPadding - 14

    /// A press against the limit changed nothing: the bar stretches toward it and springs back.
    private func stretchBar(_ stretch: HUDStretch) {
        let back = (motion ?? MotionSystem()).stretchReturn
        withAnimation(.easeOut(duration: HUDStretch.reach)) {
            reach = stretch.offset
        } completion: {
            withAnimation(.spring(response: back.response, dampingFraction: back.dampingRatio)) { reach = 0 }
        }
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

/// The line of detail a peek adds below the wings of an activity that just changed.
struct PeekDetail: View {
    let activity: Activity
    let notch: NotchMetrics
    @Environment(\.islandActions) private var actions

    var body: some View {
        let lines = Self.lines(for: activity)
        if let action = activity.peekAction {
            // The button has a fixed frame (`IslandLayout.peekActionFrame`), which the host view
            // hit-tests so a press reaches it instead of opening the island.
            HStack(spacing: 10) {
                text(lines, alignment: .leading)
                    // VoiceOver can also eject from the text, without moving to the button.
                    .namedAction(action, on: activity.id, actions)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ActionButton(activityID: activity.id, action: action, compact: true)
                    .frame(width: IslandLayout.peekActionSize.width, height: IslandLayout.peekActionSize.height)
            }
            .padding(.horizontal, IslandLayout.peekInset)
            .frame(width: notch.width + 2 * IslandLayout.peekWing, height: IslandLayout.peekDetailHeight)
        } else {
            text(lines, alignment: .center)
                .padding(.horizontal, IslandLayout.peekInset)
                .frame(width: notch.width + 2 * IslandLayout.peekWing, height: IslandLayout.peekDetailHeight)
        }
    }

    private func text(_ lines: (String, String?), alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(lines.0)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .morphTitle(activity)
            if let second = lines.1 {
                Text(second)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        // Read as one element; the action beside it stays a separate button.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spoken(lines)))
    }

    static func spoken(_ lines: (String, String?)) -> String {
        lines.1.map { "\(lines.0), \($0)" } ?? lines.0
    }

    static func lines(for activity: Activity) -> (String, String?) {
        switch activity.content {
        case .nowPlaying(let c): (c.title, c.artist.isEmpty ? nil : c.artist)
        case .timer(let t): t.isFinished ? ("\(t.label) is done", "Timer finished") : (t.label, "Timer")
        case .battery(let b):
            switch b.event {
            case .chargingStarted: ("Charging", b.minutesRemaining.map { "\(duration($0)) until full" } ?? "\(Int((b.level * 100).rounded()))%")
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

private struct IslandMotionKey: EnvironmentKey {
    static let defaultValue: MotionSystem? = nil
}

extension EnvironmentValues {
    var islandMotion: MotionSystem? {
        get { self[IslandMotionKey.self] }
        set { self[IslandMotionKey.self] = newValue }
    }
}
