import LiltCore
import SwiftUI

/// The wings beside the notch and, while the activity peeks, one line of detail below them.
/// Compact and peek are one view: when an activity peeks, the wings already on screen stay
/// where they are, as the same views, and only the extra line fades in as the island grows.
/// Each template draws into fixed-width wings so the island never changes size while an
/// activity updates.
struct ActivityWings: View {
    let activity: Activity
    let notch: NotchMetrics
    let peeking: Bool
    @Environment(\.islandMotion) private var motion

    var body: some View {
        VStack(spacing: 0) {
            WingRow(notch: notch, wing: IslandLayout.wing(for: activity.content.template)) {
                CompactLeading(activity: activity, stage: .compact)
            } trailing: {
                CompactTrailing(activity: activity, stage: .compact)
            }
            if peeking {
                PeekDetail(activity: activity, notch: notch)
                    .transition(.islandFade(motion ?? MotionSystem()))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .modifier(PeekActionAccessibility(activity: activity, enabled: peeking))
    }

    private var accessibilityText: String {
        guard peeking else { return ActivityText.title(activity) }
        let lines = PeekDetail.lines(for: activity)
        return lines.1.map { "\(lines.0), \($0)" } ?? lines.0
    }
}

/// The wings and the peek are one accessibility element, so the peek's button is offered as
/// a named action on it.
struct PeekActionAccessibility: ViewModifier {
    let activity: Activity
    let enabled: Bool
    @Environment(\.islandActions) private var actions

    func body(content: Content) -> some View {
        if enabled, let action = activity.peekAction {
            content.accessibilityAction(named: Text(action.title)) { actions?.performAction(activity.id, action.id) }
        } else {
            content
        }
    }
}

struct WingRow<Leading: View, Trailing: View>: View {
    let notch: NotchMetrics
    let wing: Double
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading()
                .frame(width: max(0, wing - LiltStyle.wingPadding), alignment: .leading)
                .padding(.leading, LiltStyle.wingPadding)
            Spacer(minLength: notch.width)
            trailing()
                .frame(width: max(0, wing - LiltStyle.wingPadding), alignment: .trailing)
                .padding(.trailing, LiltStyle.wingPadding)
        }
        .frame(width: notch.width + 2 * wing, height: notch.height)
    }
}

struct CompactLeading: View {
    let activity: Activity
    let stage: MorphStage

    var body: some View {
        switch activity.content {
        case .nowPlaying:
            SharedSlot(activity: activity, role: .artwork, stage: stage)
        case .timer:
            SharedSlot(activity: activity, role: .ring, stage: stage)
        case .battery, .generic:
            SharedSlot(activity: activity, role: .symbol, stage: stage)
        case .shelf:
            Image(systemName: "tray.full.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiltStyle.secondary)
        }
    }
}

struct CompactTrailing: View {
    let activity: Activity
    let stage: MorphStage

    var body: some View {
        switch activity.content {
        case .nowPlaying:
            SharedSlot(activity: activity, role: .bars, stage: stage)
        case .timer:
            SharedSlot(activity: activity, role: .remaining, stage: stage)
        case .battery(let battery):
            Text("\(Int((battery.level * 100).rounded()))%")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(BatteryGlyph.color(for: battery))
        case .shelf(let shelf):
            Text("\(shelf.items.count)")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(LiltStyle.secondary)
        case .generic(let generic):
            if let progress = generic.progress {
                ProgressRing(progress: progress, color: LiltStyle.accent(generic.accent), lineWidth: 2.5)
                    .frame(width: 16, height: 16)
            } else if let target = generic.countdownTo {
                Text(timerInterval: Date()...max(Date(), target), countsDown: true)
                    .font(LiltStyle.monoDigits)
                    .foregroundStyle(LiltStyle.accent(generic.accent))
            } else {
                Circle().fill(LiltStyle.accent(generic.accent)).frame(width: 6, height: 6)
            }
        }
    }
}

struct TimerText: View {
    let timer: TimerContent
    var font: Font = LiltStyle.monoDigits

    var body: some View {
        Group {
            if timer.isFinished {
                Text("Done")
            } else if let paused = timer.pausedRemaining {
                Text(Duration.seconds(paused), format: .time(pattern: paused >= 3600 ? .hourMinuteSecond : .minuteSecond))
            } else {
                Text(timerInterval: Date()...max(Date(), timer.endsAt), countsDown: true)
            }
        }
        .font(font)
        .lineLimit(1)
    }
}

struct ProgressRing: View {
    let progress: Double
    let color: Color
    var lineWidth: CGFloat = 3
    @Environment(\.islandMotion) private var motion

    var body: some View {
        ZStack {
            Circle().stroke(LiltStyle.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        // With Reduce Motion the arc jumps to each new value instead of sliding.
        .animation((motion ?? MotionSystem()).progressSpring.map { .spring(response: $0.response, dampingFraction: $0.dampingRatio) },
                   value: progress)
    }
}

struct BatteryGlyph: View {
    let battery: BatteryContent

    static func color(for battery: BatteryContent) -> Color {
        if battery.isCharging || battery.isPluggedIn { return LiltStyle.charging }
        if battery.isLowPowerMode { return LiltStyle.lowPower }
        return battery.level <= 0.2 ? LiltStyle.warning : LiltStyle.primary
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .stroke(LiltStyle.tertiary, lineWidth: 1.2)
                .frame(width: 24, height: 12)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Self.color(for: battery))
                .frame(width: max(2, 20 * battery.level), height: 8)
                .padding(.leading, 2)
            if battery.isCharging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8, weight: .black))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .frame(width: 24)
            }
        }
        .overlay(alignment: .trailing) {
            Capsule().fill(LiltStyle.tertiary).frame(width: 2, height: 4).offset(x: 3)
        }
    }
}

enum ActivityText {
    static func title(_ activity: Activity) -> String {
        switch activity.content {
        case .nowPlaying(let c): c.artist.isEmpty ? c.title : "\(c.title), \(c.artist)"
        case .timer(let t): t.isFinished ? "\(t.label) finished" : "\(t.label) timer"
        case .battery(let b): "Battery \(Int((b.level * 100).rounded())) percent\(b.isCharging ? ", charging" : "")"
        case .shelf(let s): "Shelf, \(s.items.count) \(s.items.count == 1 ? "item" : "items")"
        case .generic(let g): g.subtitle.map { "\(g.title), \($0)" } ?? g.title
        }
    }
}
