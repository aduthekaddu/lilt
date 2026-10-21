import LiltCore
import SwiftUI

struct HUDView: View {
    let hud: HUDState
    let notch: NotchMetrics

    var body: some View {
        WingRow(notch: notch, wing: IslandLayout.hudWing) {
            Image(systemName: hud.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, alignment: .leading)
        } trailing: {
            StretchingLevelBar(hud: hud, width: IslandLayout.hudWing - LiltStyle.wingPadding - 14, height: 5)
        }
        .accessibilityElement()
        .accessibilityLabel(Text(hud.spokenDescription))
    }
}

/// The open island's header with a HUD in the title's place: the closed HUD's icon and bar,
/// the bar as wide as the title area allows.
struct HeaderHUD: View {
    let hud: HUDState
    let width: CGFloat

    private static let symbolWidth: CGFloat = 16
    private static let spacing: CGFloat = 7
    /// Keeps the bar's stretch clear of the notch.
    private static let trailingMargin: CGFloat = 12

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: hud.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.symbolWidth, alignment: .leading)
            StretchingLevelBar(hud: hud, width: max(0, width - Self.symbolWidth - Self.spacing - Self.trailingMargin), height: 4)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel(Text(hud.spokenDescription))
    }
}

extension HUDState {
    var symbol: String {
        switch kind {
        case .volume:
            if isMuted || level == 0 { return "speaker.slash.fill" }
            return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboardBrightness:
            return level < 0.5 ? "light.min" : "light.max"
        }
    }

    /// The level the bar shows: a muted volume shows an empty bar whatever its level.
    var shownLevel: Double { isMuted ? 0 : level }
}

/// A HUD's level bar. A press against the limit changed nothing: the bar reaches past the
/// pressed end and springs back (`HUDStretch`), keeping its far end.
struct StretchingLevelBar: View {
    let hud: HUDState
    let width: CGFloat
    let height: CGFloat
    @Environment(\.islandMotion) private var motion
    /// Signed stretch of the bar, in points.
    @LocalState private var reach: CGFloat = 0

    var body: some View {
        LevelBar(level: hud.shownLevel)
            .frame(width: width + abs(reach), height: height)
            .offset(x: reach / 2)
            .frame(width: width, height: height)
            .animation(motion.map { Animation.spring(response: $0.spring(.hud).response, dampingFraction: 0.86) } ?? .default, value: hud.level)
            .onAppear { if let stretch = hud.stretch { stretchBar(stretch) } }
            .onChange(of: hud.stretch) { _, stretch in
                if let stretch { stretchBar(stretch) }
            }
    }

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
