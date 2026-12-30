import AppKit
import LiltCore
import Observation
import SwiftUI

/// Observable host around `CompanionEngine`. Schedules only a single one-shot reset timer while
/// a short-lived reaction (poke, dizzy, celebrate) is active; zero background work at rest.
@MainActor @Observable
final class CompanionModel {
    private(set) var engine = CompanionEngine()
    var skin: CompanionSkin = .obsidian
    var tracksPointer = true
    var hapticsEnabled = true
    @ObservationIgnored private var resetTimer: DispatchWorkItem?
    @ObservationIgnored var onSound: ((SoundCue) -> Void)?

    var mood: CompanionMood { engine.currentMood }
    var gaze: CompanionGaze { engine.gaze }

    func poke() {
        apply(.poked)
    }

    func updateContext(_ context: CompanionContext) {
        guard context != engine.context else { return }
        apply(.contextChanged(context))
    }

    func setGaze(_ gaze: CompanionGaze) {
        guard tracksPointer else {
            if engine.gaze != .center { apply(.pointerLeft) }
            return
        }
        guard gaze != engine.gaze else { return }
        apply(.gazeChanged(gaze))
    }

    func pointerLeft() {
        guard engine.gaze != .center else { return }
        apply(.pointerLeft)
    }

    func agentFinished() {
        apply(.agentFinished)
    }

    func agentFailed() {
        apply(.agentFailed)
    }

    func fileDropped() {
        apply(.fileDropped)
    }

    private func apply(_ event: CompanionEvent) {
        let effects = engine.reduce(event, now: Date())
        for effect in effects {
            switch effect {
            case .sound(let cue):
                onSound?(cue)
            case .haptic(let kind):
                guard hapticsEnabled else { continue }
                let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
                case .deny, .alert: .generic
                case .poke, .collapse, .levelEdge: .levelChange
                default: .alignment
                }
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            case .scheduleReset(let delay):
                resetTimer?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.apply(.tick) }
                }
                resetTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }
}

private struct CompanionModelKey: EnvironmentKey {
    static let defaultValue: CompanionModel? = nil
}

extension EnvironmentValues {
    var companion: CompanionModel? {
        get { self[CompanionModelKey.self] }
        set { self[CompanionModelKey.self] = newValue }
    }
}

/// Pip: Lilt's minimal geometric notch companion. Drawn purely with vector shapes so it scales
/// crisply to any open size and refresh rate with zero image assets and zero idle timers.
struct PipFaceView: View {
    let mood: CompanionMood
    let skin: CompanionSkin
    let gaze: CompanionGaze
    var size: CGFloat = 40
    /// Enables occasional natural blink while mounted on screen. Disabled under Reduce Motion.
    var blinks = true
    var onPoke: (() -> Void)? = nil

    @Environment(\.islandMotion) private var motion
    @LocalState private var isBlinking = false
    @LocalState private var pokeScale: CGFloat = 1
    @LocalState private var dizzySpin: Double = 0

    private var reduceMotion: Bool { motion?.reduceMotion == true }

    private var primaryColor: Color {
        switch mood {
        case .waiting: Color(red: 1.0, green: 0.78, blue: 0.25)
        case .celebrating: Color(red: 0.34, green: 0.94, blue: 0.56)
        case .startled: Color(red: 1.0, green: 0.38, blue: 0.34)
        case .annoyed: Color(red: 1.0, green: 0.52, blue: 0.30)
        default: LiltStyle.accent(skin.primaryColor)
        }
    }

    private var glowColor: Color {
        switch mood {
        case .waiting: Color(red: 1.0, green: 0.62, blue: 0.08)
        case .celebrating: Color(red: 0.20, green: 0.86, blue: 0.44)
        case .startled: Color(red: 1.0, green: 0.26, blue: 0.24)
        case .annoyed: Color(red: 1.0, green: 0.38, blue: 0.20)
        default: LiltStyle.accent(skin.glowColor)
        }
    }

    var body: some View {
        let micro = (motion ?? MotionSystem()).spring(.micro)
        let corner = size * 0.34
        let bodyShape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let eyeShiftX = reduceMotion ? 0 : CGFloat(gaze.x) * size * 0.09
        let eyeShiftY = reduceMotion ? 0 : CGFloat(gaze.y) * size * 0.07

        ZStack {
            bodyShape
                .fill(
                    RadialGradient(
                        colors: [glowColor.opacity(0.28), Color(white: 0.08)],
                        center: .center,
                        startRadius: size * 0.05,
                        endRadius: size * 0.72
                    )
                )
            bodyShape
                .stroke(
                    LinearGradient(
                        colors: [primaryColor.opacity(0.42), glowColor.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(1, size * 0.028)
                )

            // Facial features move softly with the pointer gaze.
            VStack(spacing: size * 0.09) {
                eyesRow
                if mood == .swallowing {
                    Circle()
                        .stroke(primaryColor, lineWidth: max(1.4, size * 0.055))
                        .frame(width: size * 0.19, height: size * 0.19)
                } else if mood == .celebrating || mood == .dancing {
                    smileArc.scaledShape()
                        .stroke(primaryColor.opacity(0.85), style: StrokeStyle(lineWidth: max(1.2, size * 0.045), lineCap: .round))
                        .frame(width: size * 0.22, height: size * 0.09)
                }
            }
            .offset(x: eyeShiftX, y: eyeShiftY)
            .animation(.spring(response: micro.response, dampingFraction: micro.dampingRatio), value: gaze)

            if mood == .celebrating {
                celebrationSparks
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(pokeScale)
        .shadow(color: glowColor.opacity(0.32), radius: size * 0.18, y: size * 0.04)
        .contentShape(bodyShape)
        .onTapGesture {
            guard let onPoke else { return }
            onPoke()
            guard !reduceMotion else { return }
            withAnimation(.spring(response: 0.14, dampingFraction: 0.55)) { pokeScale = 0.86 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
                withAnimation(.spring(response: micro.response, dampingFraction: micro.dampingRatio)) { pokeScale = 1.0 }
            }
        }
        .task(id: blinks && !reduceMotion && (mood == .calm || mood == .curious || mood == .working)) {
            guard blinks, !reduceMotion, mood == .calm || mood == .curious || mood == .working else {
                isBlinking = false
                return
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4.2)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.07)) { isBlinking = true }
                do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                withAnimation(.easeOut(duration: 0.10)) { isBlinking = false }
            }
        }
        .onChange(of: mood, initial: true) { _, newMood in
            if newMood == .dizzy, !reduceMotion {
                dizzySpin = 0
                withAnimation(.linear(duration: 0.85).repeatCount(3, autoreverses: false)) { dizzySpin = 360 }
            } else {
                dizzySpin = 0
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Pip, \(mood.spokenState)"))
        .accessibilityAddTraits(onPoke != nil ? .isButton : .isImage)
        .accessibilityAction { onPoke?() }
    }

    @ViewBuilder private var eyesRow: some View {
        let gap = size * 0.17
        HStack(spacing: gap) {
            eye(isRight: false)
            eye(isRight: true)
        }
    }

    @ViewBuilder private func eye(isRight: Bool) -> some View {
        let eyeW = size * 0.17
        let eyeH = size * 0.25
        switch mood {
        case .calm, .curious, .waiting:
            let openFactor: CGFloat = isBlinking ? 0.14 : (mood == .waiting ? 1.12 : (mood == .curious ? 1.06 : 1.0))
            Capsule(style: .continuous)
                .fill(primaryColor)
                .frame(width: eyeW, height: max(2, eyeH * openFactor))
                .overlay(alignment: .topLeading) {
                    if !isBlinking {
                        Circle()
                            .fill(Color.white.opacity(0.75))
                            .frame(width: max(1.5, eyeW * 0.34), height: max(1.5, eyeW * 0.34))
                            .offset(x: eyeW * 0.18, y: eyeH * 0.14)
                    }
                }
        case .working:
            RoundedRectangle(cornerRadius: eyeW * 0.4, style: .continuous)
                .fill(primaryColor)
                .frame(width: eyeW * 1.15, height: max(2, eyeH * (isBlinking ? 0.16 : 0.62)))
        case .dancing, .celebrating:
            happyArc.scaledShape()
                .stroke(primaryColor, style: StrokeStyle(lineWidth: max(1.6, size * 0.06), lineCap: .round))
                .frame(width: eyeW * 1.25, height: eyeH * 0.55)
        case .startled:
            chevronEye(pointsRight: !isRight).scaledShape()
                .stroke(primaryColor, style: StrokeStyle(lineWidth: max(1.6, size * 0.06), lineCap: .round, lineJoin: .round))
                .frame(width: eyeW * 1.1, height: eyeH * 0.72)
        case .swallowing:
            Circle()
                .fill(primaryColor)
                .frame(width: eyeW * 1.08, height: eyeW * 1.08)
        case .poked:
            if isRight {
                Capsule()
                    .fill(primaryColor)
                    .frame(width: eyeW * 1.15, height: max(2, size * 0.06))
            } else {
                Capsule(style: .continuous)
                    .fill(primaryColor)
                    .frame(width: eyeW * 1.05, height: eyeH * 1.05)
            }
        case .annoyed:
            Capsule(style: .continuous)
                .fill(primaryColor)
                .frame(width: eyeW, height: eyeH * 0.76)
                .rotationEffect(.degrees(isRight ? -16 : 16))
        case .dizzy:
            Circle()
                .trim(from: 0.12, to: 0.88)
                .stroke(primaryColor, style: StrokeStyle(lineWidth: max(1.5, size * 0.055), lineCap: .round))
                .frame(width: eyeW * 1.25, height: eyeW * 1.25)
                .rotationEffect(.degrees(isRight ? -dizzySpin : dizzySpin))
        case .sleepy:
            Capsule()
                .fill(primaryColor.opacity(0.75))
                .frame(width: eyeW * 1.15, height: max(2, size * 0.065))
        }
    }

    private var happyArc: Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 1))
            path.addQuadCurve(to: CGPoint(x: 1, y: 1), control: CGPoint(x: 0.5, y: 0))
        }
    }

    private var smileArc: Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 0))
            path.addQuadCurve(to: CGPoint(x: 1, y: 0), control: CGPoint(x: 0.5, y: 1))
        }
    }

    private func chevronEye(pointsRight: Bool) -> Path {
        Path { path in
            if pointsRight {
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 1, y: 0.5))
                path.addLine(to: CGPoint(x: 0, y: 1))
            } else {
                path.move(to: CGPoint(x: 1, y: 0))
                path.addLine(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: 1, y: 1))
            }
        }
    }

    private var celebrationSparks: some View {
        ZStack {
            Image(systemName: "sparkle")
                .font(.system(size: max(6, size * 0.16), weight: .bold))
                .foregroundStyle(primaryColor)
                .offset(x: -size * 0.34, y: -size * 0.34)
            Image(systemName: "sparkle")
                .font(.system(size: max(5, size * 0.12), weight: .bold))
                .foregroundStyle(primaryColor.opacity(0.85))
                .offset(x: size * 0.36, y: -size * 0.28)
        }
        .allowsHitTesting(false)
    }
}

private extension Path {
    /// Scales a unit-square path to fill the enclosing SwiftUI Shape frame.
    func scaledShape() -> UnitPathShape { UnitPathShape(path: self) }
}

private struct UnitPathShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path {
        let transform = CGAffineTransform(scaleX: rect.width, y: rect.height)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return path.applying(transform)
    }
}
