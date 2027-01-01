import AppKit
import LiltCore
import QuartzCore
import SwiftUI

extension AgentWork {
    /// The colour of this kind of work in the score.
    var color: Color {
        switch self {
        case .read: Color(red: 0.56, green: 0.70, blue: 0.92)
        case .search: Color(red: 0.42, green: 0.80, blue: 0.94)
        case .edit: Color(red: 0.40, green: 0.90, blue: 0.62)
        case .run: Color(red: 1.00, green: 0.76, blue: 0.34)
        case .browse: Color(red: 0.72, green: 0.62, blue: 1.00)
        case .delegate: Color(red: 1.00, green: 0.56, blue: 0.78)
        case .plan: Color(red: 0.88, green: 0.90, blue: 0.96)
        case .other: Color(red: 0.70, green: 0.76, blue: 0.84)
        }
    }
}

/// The score of a turn: every tool call is one bar, as in the bars that dance to music. Its colour is the
/// kind of work, its height is how much it did, and red is a call that failed. New ones come in at the end.
struct AgentScore: View {
    let steps: [AgentStep]
    /// The turn is running, so the end of the score is alive.
    let isLive: Bool
    let places: Int
    var bar: CGFloat = 3
    var gap: CGFloat = 2
    let height: CGFloat
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let isBetween = isLive && steps.last?.outcome != .running
        HStack(spacing: gap) {
            ForEach(steps.suffix(places - (isBetween ? 1 : 0))) { step in
                Bar(step: step, isLast: step.id == steps.last?.id, width: bar, height: height)
                    .transition(.scale(scale: 0.1).combined(with: .opacity))
            }
            // Where the next bar comes, while the agent thinks.
            if isBetween { Circle().fill(Color.white).frame(width: bar, height: bar).modifier(Breath(isLive: true)) }
        }
        .frame(width: CGFloat(places) * (bar + gap) - gap, height: height, alignment: .trailing)
        .background(alignment: .trailing) { rests }
        .animation(spring, value: steps)
        .accessibilityHidden(true)
    }

    /// Dots where no bar is yet, as rests in a score.
    private var rests: some View {
        HStack(spacing: gap) {
            ForEach(0..<places, id: \.self) { _ in Circle().fill(Color.white.opacity(0.13)).frame(width: bar, height: bar) }
        }
    }

    private var spring: Animation? {
        guard let motion, !motion.reduceMotion else { return nil }
        let spec = motion.spring(.shift)
        return .spring(response: spec.response, dampingFraction: spec.dampingRatio)
    }

    private struct Bar: View {
        let step: AgentStep
        /// Of several that run at once, only the last one breathes.
        let isLast: Bool
        let width: CGFloat, height: CGFloat

        var body: some View {
            let color = step.outcome == .failed ? LiltStyle.warning : step.work.color
            Capsule()
                .fill(color.gradient)
                .frame(width: width, height: max(width, height * step.weight))
                .modifier(Breath(isLive: isLast && step.outcome == .running))
                .opacity(step.outcome == .running ? 1 : 0.86)
        }
    }
}

/// The score on the open page. Once the turn is over it can be heard, and while it is, words about it take the score's place.
struct AgentScorePlayer: View {
    let activity: ActivityID
    let board: AgentBoard
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let session = board.front
        HStack(spacing: openSize.scale(10)) {
            if let tune = board.tuneAction {
                Button { actions?.performAction(activity, tune.id) } label: {
                    Image(systemName: tune.symbol ?? "play.fill").font(.system(size: openSize.scale(11), weight: .bold))
                        .contentTransition(motion?.reduceMotion == true ? .identity : .symbolEffect(.replace))
                        .animation(.snappy(duration: 0.25), value: tune.symbol)
                }
                .buttonStyle(AgentButtonStyle(isMain: false, isDanger: false, height: openSize.scale(28), size: openSize.scale(12), fills: false, isRound: true))
                .help(tune.title)
                .accessibilityLabel(Text(tune.title))
            }
            GeometryReader { proxy in
                let bar = openSize.scale(4), gap = openSize.scale(3)
                Group {
                    if let playback = board.playback {
                        Text(playback.words(for: session.turnLength(at: Date()), calls: session.run.calls)).font(.system(size: openSize.scale(12), weight: .medium))
                            .foregroundStyle(LiltStyle.secondary).lineLimit(1)
                    } else {
                        AgentScore(steps: session.steps, isLive: session.phase.isBusy, places: max(1, Int((proxy.size.width + gap) / (bar + gap))), bar: bar, gap: gap,
                                   height: proxy.size.height * 0.86)
                    }
                }
                .transition(.textReplace(motion ?? MotionSystem()))
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            }
        }
    }
}

/// A slow pulse on whatever is going on right now, or nothing when the music bars are set to rest.
struct Breath: ViewModifier {
    let isLive: Bool
    @Environment(\.visualizerMode) private var mode
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        content.overlay { if isLive, mode != .still, motion?.reduceMotion != true { BreathShade() } }
    }
}

/// Darkens the bar under it and lets it light up again. An agent works for hours, and a pulse that SwiftUI
/// redraws took 2 to 3 % of a processor all that time. One small layer that a slow display link sets takes a tenth of it.
private struct BreathShade: NSViewRepresentable {
    func makeNSView(context: Context) -> Shade { Shade() }
    func updateNSView(_ view: Shade, context: Context) {}

    final class Shade: SeenView {
        private let shade = CALayer()
        private var link: CADisplayLink?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            shade.backgroundColor = .black
            shade.opacity = 0
            layer?.addSublayer(shade)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        deinit { link?.invalidate() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            set {
                shade.frame = bounds
                shade.cornerRadius = min(bounds.width, bounds.height) / 2
            }
        }

        override func seenChanged() {
            guard isSeen != (link != nil) else { return }
            link?.invalidate()
            link = nil
            guard isSeen else { return }
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = FramePace.breath.range()
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            set { shade.opacity = Float(0.22 - 0.22 * cos(link.targetTimestamp * 2 * .pi / 2.4)) }
        }

        private func set(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }
    }
}
