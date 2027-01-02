import LiltCore
import SwiftUI

struct HUDView: View {
    let hud: HUDState
    let notch: NotchMetrics
    @Environment(\.showsHUDPercentage) private var showsPercentage
    @Environment(\.islandMotion) private var motion

    private static let readoutWidth: CGFloat = 34
    private static let barReadoutGap: CGFloat = 7
    /// Keeps the bar's stretch clear of the notch and wing edge.
    private static let stretchClearance: CGFloat = 14

    var body: some View {
        let wing = IslandLayout(notch: notch, showsHUDPercentage: showsPercentage).hudWing(for: hud)
        let innerWidth = max(0, wing - LiltStyle.wingPadding)
        let barWidth = showsPercentage
            ? max(28, innerWidth - Self.readoutWidth - Self.barReadoutGap - Self.stretchClearance / 2)
            : max(28, innerWidth - Self.stretchClearance)
        WingRow(notch: notch, wing: wing) {
            HStack(spacing: 5) {
                Image(systemName: hud.symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(hud.iconTint)
                    .modifier(SymbolChange())
                    .frame(width: 19, alignment: .leading)
                if let target = hud.targetBadge {
                    InPlaceSwap(key: target, alignment: .leading) {
                        Text(target)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(LiltStyle.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.86)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } trailing: {
            HStack(spacing: Self.barReadoutGap) {
                StretchingLevelBar(hud: hud, width: barWidth, height: 5.5)
                if showsPercentage {
                    HUDPercentageLabel(hud: hud, fontSize: 10.5, reduceMotion: motion?.reduceMotion == true)
                        .frame(width: Self.readoutWidth, alignment: .trailing)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(hud.spokenDescription))
    }
}

/// The open island's header with a HUD in the title's place: the closed HUD's icon, optional
/// target name and percentage readout, and a bar spanning the available wing width.
struct HeaderHUD: View {
    let hud: HUDState
    let width: CGFloat
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.showsHUDPercentage) private var showsPercentage
    @Environment(\.islandMotion) private var motion

    private var symbolWidth: CGFloat { openSize.scale(16) }
    private var spacing: CGFloat { openSize.scale(7) }
    private var readoutWidth: CGFloat { openSize.scale(31) }
    private var readoutGap: CGFloat { openSize.scale(7) }
    /// Keeps the bar's stretch clear of the notch.
    private static let trailingMargin: CGFloat = 12

    var body: some View {
        let contentWidth = max(0, width - symbolWidth - spacing - Self.trailingMargin)
        let reduceMotion = motion?.reduceMotion == true
        HStack(spacing: spacing) {
            Image(systemName: hud.symbol)
                .font(.system(size: openSize.scale(11.5), weight: .semibold))
                .foregroundStyle(hud.iconTint)
                .modifier(SymbolChange())
                .frame(width: symbolWidth, alignment: .leading)
            if let target = hud.targetBadge {
                VStack(alignment: .leading, spacing: openSize.scale(2.5)) {
                    HStack(spacing: 4) {
                        InPlaceSwap(key: target, alignment: .leading) {
                            Text(target)
                                .font(.system(size: openSize.scale(9.5), weight: .medium))
                                .foregroundStyle(LiltStyle.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if showsPercentage {
                            Spacer(minLength: 2)
                            HUDPercentageLabel(hud: hud, fontSize: openSize.scale(9.5), reduceMotion: reduceMotion)
                                .fixedSize()
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    StretchingLevelBar(hud: hud, width: contentWidth, height: openSize.scale(3.5))
                }
            } else {
                let showInlineReadout = showsPercentage && contentWidth >= readoutWidth + readoutGap + openSize.scale(28)
                let barWidth = showInlineReadout ? max(0, contentWidth - readoutWidth - readoutGap) : contentWidth
                HStack(spacing: readoutGap) {
                    StretchingLevelBar(hud: hud, width: barWidth, height: openSize.scale(4))
                    if showInlineReadout {
                        HUDPercentageLabel(hud: hud, fontSize: openSize.scale(10), reduceMotion: reduceMotion)
                            .frame(width: readoutWidth, alignment: .trailing)
                    }
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel(Text(hud.spokenDescription))
    }
}

private struct HUDPercentageLabel: View {
    let hud: HUDState
    let fontSize: CGFloat
    let reduceMotion: Bool

    var body: some View {
        Text(hud.percentageText)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(hud.isMuted ? LiltStyle.warning : LiltStyle.secondary)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

/// How a symbol becomes another: the old one shrinks away and the new one grows in its place. With
/// Reduce Motion they cross-fade; the system's own effect does not know of Lilt's switch.
struct SymbolChange: ViewModifier {
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        content.contentTransition(motion?.reduceMotion == true ? .opacity : .symbolEffect(.replace))
    }
}

extension View {
    /// With Reduce Motion this takes its new place and size at once, whatever spring the change came
    /// with. It goes inside the view's own `animation`, which would otherwise have the last word.
    func jumpsWithReduceMotion() -> some View { modifier(ReduceMotionJump()) }
}

private struct ReduceMotionJump: ViewModifier {
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        content.transaction { if motion?.reduceMotion == true { $0.animation = nil } }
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

    var iconTint: Color {
        switch kind {
        case .volume: isMuted ? LiltStyle.warning : LiltStyle.primary
        case .brightness: LiltStyle.primary
        case .keyboardBrightness: level > 0 ? LiltStyle.keyboardGlow : LiltStyle.secondary
        }
    }

    var barTint: Color {
        switch kind {
        case .volume, .brightness: LiltStyle.primary
        case .keyboardBrightness: LiltStyle.keyboardGlow
        }
    }

    /// The level the bar shows: a muted volume shows an empty bar whatever its level.
    var shownLevel: Double { isMuted ? 0 : level }
}

/// A HUD's level bar. A press against the limit changed nothing: the bar reaches past the
/// pressed end, keeping its far end, stays there while a held key repeats, and springs back
/// (`HUDStretch`). With Reduce Motion it does not reach, and shows a new level at once.
struct StretchingLevelBar: View {
    let hud: HUDState
    let width: CGFloat
    let height: CGFloat
    @Environment(\.islandMotion) private var motion
    /// Signed stretch of the bar, in points.
    @LocalState private var reach: CGFloat = 0

    var body: some View {
        let spring = (motion ?? MotionSystem()).spring(.hud)
        LevelBar(level: hud.shownLevel, tint: hud.barTint, isMuted: hud.isMuted)
            .frame(width: width + abs(reach), height: height)
            .offset(x: reach / 2)
            .frame(width: width, height: height)
            .jumpsWithReduceMotion()
            .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: hud.shownLevel)
            .onChange(of: hud.stretch, initial: true) { _, stretch in
                guard let stretch, motion?.reduceMotion != true else { return }
                withAnimation(.easeOut(duration: HUDStretch.reach)) { reach = stretch.offset }
            }
            // Every press starts this again, so only the last one of a held key lets the bar go.
            .task(id: hud.stretch) {
                if hud.stretch != nil { try? await Task.sleep(for: .seconds(HUDStretch.hold)) }
                guard !Task.isCancelled, reach != 0 else { return }
                let back = (motion ?? MotionSystem()).stretchReturn
                withAnimation(.spring(response: back.response, dampingFraction: back.dampingRatio)) { reach = 0 }
            }
    }
}

struct LevelBar: View {
    let level: Double
    var tint: Color = LiltStyle.primary
    var isMuted: Bool = false

    var body: some View {
        ZStack {
            Capsule()
                .fill(isMuted ? LiltStyle.warning.opacity(0.20) : LiltStyle.track)
                .overlay(
                    Capsule()
                        .strokeBorder(isMuted ? LiltStyle.warning.opacity(0.32) : Color.white.opacity(0.08), lineWidth: 0.5)
                )
            LevelFill(level: level)
                .fill(LinearGradient(colors: [tint.opacity(0.86), tint], startPoint: .leading, endPoint: .trailing))
        }
    }
}

/// The filled part of a level bar. Its length is cut to the track in every frame, not only at
/// rest, so a spring passing its target never draws outside.
private struct LevelFill: Shape {
    var level: Double

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in track: CGRect) -> Path {
        // The smallest step a key takes still shows a whole dot. Below that the dot slides out
        // of sight at the left end, so a bar on its way to 0 empties without a jump.
        let dot = track.height * min(1, level * Double(LevelStep.fine))
        let length = min(track.width, max(dot, track.width * level))
        guard length > 0 else { return Path() }
        let capsule = max(length, track.height)
        let fill = Capsule().path(in: CGRect(x: track.minX + length - capsule, y: track.minY, width: capsule, height: track.height))
        return length < capsule ? fill.intersection(Capsule().path(in: track)) : fill
    }
}

/// The line of detail a peek adds below the wings of an activity that just changed.
///
/// One layout with and without an action, so a peek that gains or loses its button (a drive
/// starting to eject) keeps the same text views, and the title stays the one `morphTitle` element.
/// Words that change in place are replaced quickly (`AnyTransition.textReplace`) rather than
/// cross-faded on the presentation's spring.
struct PeekDetail: View {
    let activity: Activity
    let notch: NotchMetrics
    /// The pointer is on the peek, so the close button shows.
    let hovered: Bool
    let dismiss: () -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let lines = Self.lines(for: activity)
        let action = activity.peekAction
        let alignment: HorizontalAlignment = action == nil ? .center : .leading
        // The button has a fixed frame (`IslandLayout.peekActionFrame`), which the host view
        // hit-tests so a press reaches it instead of opening the island.
        HStack(spacing: 10) {
            text(lines, alignment: alignment)
                // VoiceOver can also press the action from the text, without moving to the button.
                // Always the same modifier, so gaining or losing the action keeps the text's identity.
                .accessibilityActions {
                    if let action {
                        Button(action.title) { actions?.performAction(activity.id, action.id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
            if let action {
                ActionButton(activityID: activity.id, action: action, compact: true)
                    .frame(width: IslandLayout.peekActionSize.width, height: IslandLayout.peekActionSize.height)
                    .transition(.islandFade(motion ?? MotionSystem()))
            }
        }
        .padding(.horizontal, IslandLayout.peekInset)
        .frame(width: notch.width + 2 * IslandLayout.peekWing, height: IslandLayout.peekDetailHeight)
        // In a fixed place too (`IslandLayout.peekDismissFrame`), for the same reason.
        .overlay(alignment: .leading) {
            PeekDismissButton(shows: hovered, dismiss: dismiss)
                .frame(width: IslandLayout.peekInset)
        }
    }

    private func text(_ lines: (String, String?), alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            let lineAlignment = Alignment(horizontal: alignment, vertical: .center)
            InPlaceSwap(key: lines.0, alignment: lineAlignment) {
                Text(lines.0)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LiltStyle.primary)
                    .multilineTextAlignment(.center)
            }
            .morphTitle(activity)
            .lineLimit(allowsTwoLines && lines.1 == nil ? 2 : 1)
            if let second = lines.1 {
                InPlaceSwap(key: second, alignment: lineAlignment) {
                    Text(second)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                }
                .transition(.textReplace(motion ?? MotionSystem()))
            }
        }
        .truncationMode(.tail)
        // Read as one element; the action beside it stays a separate button.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spoken(lines)))
    }

    private var allowsTwoLines: Bool {
        if case .timer(let timer) = activity.content { return timer.groupTitle != nil }
        return activity.holdsPeek
    }

    static func spoken(_ lines: (String, String?)) -> String {
        lines.1.map { "\(lines.0), \($0)" } ?? lines.0
    }

    static func lines(for activity: Activity) -> (String, String?) {
        switch activity.content {
        case .nowPlaying(let c): (c.title, c.artist.isEmpty ? nil : c.artist)
        case .timer(let t):
            if let title = t.groupTitle { (title, nil) }
            else if t.isFinished { ("\(t.label) is done", "Timer finished") }
            else { (t.label, "Timer") }
        case .battery(let b):
            switch b.event {
            case .chargingStarted: ("Charging", b.minutesRemaining.map { "\(duration($0)) until full" } ?? "\(Int((b.level * 100).rounded()))%")
            case .chargingStopped: ("On battery", "\(Int((b.level * 100).rounded()))% remaining")
            case .full: ("Fully charged", nil)
            case .low, .critical: ("Low battery", "\(Int((b.level * 100).rounded()))% remaining")
            case .lowPowerOn: ("Low Power Mode", "On")
            }
        case .generic(let g): (g.title, g.subtitle)
        case .agents(let board): (board.front.project, AgentWords.peek(board.front))
        case .shelf(let s): ("\(s.items.count) on the shelf", s.items.last?.name)
        case .clipboard(let c): (c.summary, c.items.first?.preview)
        case .files(let work): (work.title, work.detail)
        case .vitals: ("Vitals", nil)
        }
    }

    private static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

/// The buttons of a peek that waits for an answer, in a row below its line of detail. They sit in
/// the frames of `IslandLayout.peekActionFrames`, which the host view hit-tests.
struct PeekAnswers: View {
    let activity: Activity
    let notch: NotchMetrics

    var body: some View {
        let answers = activity.peekAnswers
        HStack(spacing: IslandLayout.peekAnswerGap) {
            ForEach(answers) {
                ActionButton(activityID: activity.id, action: $0, compact: true)
                    .frame(width: IslandLayout.peekAnswerWidth(count: answers.count, notchWidth: notch.width))
            }
        }
        .frame(width: notch.width + 2 * IslandLayout.peekWing, height: IslandLayout.peekActionSize.height)
    }
}

/// Sends a peek away before its time. It shows while the pointer is on the peek, and VoiceOver
/// finds it whether it shows or not.
struct PeekDismissButton: View {
    let shows: Bool
    let dismiss: () -> Void
    @Environment(\.islandMotion) private var motion

    var body: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 7.5, weight: .heavy))
                .foregroundStyle(LiltStyle.primary)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.white.opacity(0.2)))
                .opacity(shows ? 1 : 0)
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: shows)
                .frame(width: IslandLayout.peekDismissSide, height: IslandLayout.peekDismissSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Close pop-up"))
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
