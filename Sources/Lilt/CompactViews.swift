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
    /// The pointer is on the island, so a peek offers its close button.
    let hovered: Bool
    let dismissPeek: () -> Void
    @Environment(\.islandMotion) private var motion

    var body: some View {
        // The wings speak as one element and, while peeking, step aside for the peek's text (one
        // element) and its action (a button of its own). The wings' elements are an overlay the size
        // of the wings, so their frames are where the wings are, and they can change without
        // touching the views that draw the wings (their identity carries the morph).
        VStack(spacing: 0) {
            WingRow(notch: notch, wing: IslandLayout.wing(for: activity.content.template)) {
                CompactLeading(activity: activity, stage: .compact)
            } trailing: {
                CompactTrailing(activity: activity, stage: .compact)
            }
            .accessibilityHidden(true)
            .overlay {
                WingsAccessibility(activity: activity, wing: CGFloat(IslandLayout.wing(for: activity.content.template)))
                    .accessibilityHidden(peeking)
            }
            if peeking {
                if case .agents(let board) = activity.content, let peek = IslandLayout(notch: notch).agentPeek(activity) {
                    AgentPeekDetail(activity: activity, board: board, peek: peek, width: notch.width + 2 * AgentPeek.wing, hovered: hovered, dismiss: dismissPeek)
                        .transition(.islandFade(motion ?? MotionSystem()))
                } else if case .devices(let board) = activity.content {
                    DevicePeekDetail(board: board, notch: notch, hovered: hovered, dismiss: dismissPeek)
                        .transition(.islandFade(motion ?? MotionSystem()))
                } else {
                    PeekDetail(activity: activity, notch: notch, hovered: hovered, dismiss: dismissPeek)
                        .transition(.islandFade(motion ?? MotionSystem()))
                    if !activity.peekAnswers.isEmpty {
                        PeekAnswers(activity: activity, notch: notch)
                            .transition(.islandFade(motion ?? MotionSystem()))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The wings as VoiceOver reads them: the activity in one phrase, which offers its `closedActions`, and
/// its first action as a button over the trailing wing, unless it is one of several answers. The
/// wings draw no button, but a drive or event stays in them after its peek, and its action must
/// stay reachable. Neither element takes clicks: the closed island claims those, and an
/// accessibility press does not hit-test.
private struct WingsAccessibility: View {
    let activity: Activity
    let wing: CGFloat
    @Environment(\.islandActions) private var actions

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(ActivityText.title(activity)))
                .accessibilityAddTraits(.isStaticText)
                .accessibilityActions {
                    ForEach(activity.closedActions) { action in
                        Button(action.title) { actions?.performAction(activity.id, action.id) }
                    }
                }
            if let action = activity.peekAction {
                Color.clear
                    .frame(width: wing)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(action.title))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { actions?.performAction(activity.id, action.id) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
    }
}

/// The second activity, in a round bubble beside the right wing: its cover, its ring or its symbol.
/// Nothing in it moves by itself but the ring of a running timer, which ticks once a second.
struct ActivityBubble: View {
    /// Nil while the bubble waits behind the wing.
    let activity: Activity?
    let notch: NotchMetrics
    let geometry: BubbleGeometry
    let highContrast: Bool
    let open: () -> Void
    @Environment(\.islandMotion) private var motion

    var body: some View {
        Circle().fill(Color.black)
            .overlay { if highContrast { Circle().stroke(Color.white.opacity(0.28), lineWidth: 1) } }
            .overlay {
                if let activity {
                    BubbleContent(activity: activity, side: BubbleGeometry.diameter(notch: notch) - 8)
                        .id(activity.id)
                        .transition(.islandFade(motion ?? MotionSystem()))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(ActivityText.title(activity)))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(.default, open)
                }
            }
            .frame(width: geometry.diameter, height: geometry.diameter)
            // What arrives in or leaves a moving bubble moves with it.
            .geometryGroup()
            .offset(x: geometry.x, y: geometry.y - geometry.diameter / 2)
        // Not `allowsHitTesting(false)`: the window server then gives a press here to the menu bar.
        // The host view takes the clicks while the island is closed.
    }
}

private struct BubbleContent: View {
    let activity: Activity
    let side: CGFloat
    @Environment(\.islandAccent) private var accent

    var body: some View {
        switch activity.content {
        case .nowPlaying:
            CoverArt(radius: side / 2).frame(width: side, height: side)
        case .timer(let timer):
            TimerRing(timer: timer, stage: .compact).frame(width: side, height: side)
        case .generic(let generic):
            if let progress = generic.progress {
                ProgressRing(progress: progress, color: accent ?? LiltStyle.accent(generic.accent), lineWidth: 2.5)
                    .frame(width: side, height: side)
                    .overlay {
                        Image(systemName: generic.symbol)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(LiltStyle.accent(generic.accent))
                    }
            } else {
                SharedElement(activity: activity, role: .symbol, stage: .compact)
            }
        case .battery:
            SharedElement(activity: activity, role: .symbol, stage: .compact).scaleEffect(0.75)
        case .agents:
            SharedElement(activity: activity, role: .symbol, stage: .compact)
        case .shelf:
            ShelfSymbol()
        case .devices(let board):
            DeviceSymbol(board: board).scaleEffect(0.85)
        case .clipboard:
            Image(systemName: "doc.on.clipboard.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(LiltStyle.secondary)
        case .files(let work):
            FileWorkPicture(work: work, isOpen: false).frame(width: side, height: side).clipShape(Circle())
                .overlay {
                    if let share = work.progress {
                        ProgressRing(progress: share, color: accent ?? LiltStyle.defaultAccent, lineWidth: 2.5)
                    }
                }
        case .vitals:
            // Never in the closed island (`Activity.showsWhenClosed`).
            EmptyView()
        }
    }
}

/// The shelf as the closed island shows it.
private struct ShelfSymbol: View {
    var body: some View {
        Image(systemName: "tray.full.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(LiltStyle.secondary)
    }
}

/// The device whose pop-up is up.
private struct DeviceSymbol: View {
    let board: DeviceBoard

    var body: some View {
        if let device = board.fronts.first {
            Image(systemName: device.kind.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(LiltStyle.primary)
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
        case .battery, .generic, .agents:
            SharedSlot(activity: activity, role: .symbol, stage: stage)
        case .devices(let board):
            DeviceSymbol(board: board)
        case .shelf:
            ShelfSymbol()
        case .clipboard:
            Image(systemName: "doc.on.clipboard.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(LiltStyle.secondary)
        case .files:
            SharedSlot(activity: activity, role: .picture, stage: stage)
        case .vitals:
            // Never in the closed island (`Activity.showsWhenClosed`).
            EmptyView()
        }
    }
}

struct CompactTrailing: View {
    let activity: Activity
    let stage: MorphStage
    @Environment(\.islandAccent) private var accent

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
        case .devices(let board):
            if let battery = board.frontBattery { Text("\(battery.percent)%").font(LiltStyle.monoDigits).foregroundStyle(battery.isLow ? LiltStyle.warning : LiltStyle.primary) }
        case .shelf(let shelf):
            Text("\(shelf.items.count)")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(LiltStyle.secondary)
        case .clipboard(let clip):
            Text("\(clip.items.count)")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(LiltStyle.secondary)
        case .vitals:
            EmptyView()
        case .generic(let generic):
            if let progress = generic.progress {
                ProgressRing(progress: progress, color: accent ?? LiltStyle.accent(generic.accent), lineWidth: 2.5)
                    .frame(width: 16, height: 16)
            } else if let target = generic.countdownTo {
                TimelineView(ShortCountdownSchedule(end: target)) { context in
                    Text(ShortCountdown.words(left: target.timeIntervalSince(context.date)))
                }
                .font(LiltStyle.monoDigits)
                .foregroundStyle(LiltStyle.accent(generic.accent))
                .lineLimit(1)
            } else {
                Circle().fill(LiltStyle.accent(generic.accent)).frame(width: 6, height: 6)
            }
        case .agents(let board):
            AgentCompactTrailing(board: board)
        case .files(let work):
            FileWorkMark(work: work, tint: accent ?? LiltStyle.defaultAccent)
        }
    }
}

private struct ShortCountdownSchedule: TimelineSchedule {
    let end: Date

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        ShortCountdown.changes(from: start, to: end).thenNever
    }
}

struct TimerText: View {
    let timer: TimerContent
    var font: Font = LiltStyle.monoDigits

    var body: some View {
        Group {
            if timer.isFinished {
                Text("Done")
            } else if let beat = timer.beat {
                // Not `Text(timerInterval:)`, which changes about 30 ms after the second. When two
                // ticks are that close, SwiftUI draws at the display's rate from one to the other.
                TimelineView(.periodic(from: beat, by: 1)) { context in
                    time(timer.remaining(at: context.date).rounded())
                }
            } else {
                time(timer.remaining(at: .now).rounded(.up))
            }
        }
        .font(font)
        .lineLimit(1)
    }

    private func time(_ seconds: TimeInterval) -> some View {
        Text(Duration.seconds(seconds), format: .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
            .accessibilityLabel(Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes, .seconds], width: .wide)))
    }
}

struct ProgressRing<Step: Equatable>: View {
    let progress: Double
    let color: Color
    var lineWidth: CGFloat = 3
    /// The arc slides to its new place when this changes, and otherwise moves there at once.
    let slidesWith: Step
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
                   value: slidesWith)
    }
}

extension ProgressRing where Step == Double {
    /// A ring that slides to every new value.
    init(progress: Double, color: Color, lineWidth: CGFloat = 3) {
        self.init(progress: progress, color: color, lineWidth: lineWidth, slidesWith: progress)
    }
}

struct BatteryGlyph: View {
    let battery: BatteryContent

    static func color(for battery: BatteryContent) -> Color {
        // Plugged in, a battery that is announced as low is still running down.
        let runsDown = battery.event == .low || battery.event == .critical
        if battery.isCharging || (battery.isPluggedIn && !runsDown) { return LiltStyle.charging }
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
        case .clipboard(let c): "Clipboard, \(c.items.count) \(c.items.count == 1 ? "clip" : "clips")"
        case .generic(let g): g.subtitle.map { "\(g.title), \($0)" } ?? g.title
        case .devices(let board): board.spoken
        case .vitals: "Vitals"
        case .agents(let board): AgentWords.spoken(board)
        case .files(let work): "\(work.title), \(work.detail)"
        }
    }
}
