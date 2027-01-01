import LiltCore
import SwiftUI

/// Pip, Lilt's companion: a music note with a face. The head is its body, and the flag on the stem is
/// its ear. Every expression is the same drawing in another pose, so one flows into the next.
struct PipView: View {
    let mood: CompanionMood
    let tint: ActivityColor
    var gaze: CompanionGaze = .center
    let size: CGFloat
    /// It is shown much smaller than it is drawn, so it leaves out what would not be seen.
    var isTiny = false
    /// Pip hops once each time this changes.
    var beat = 0
    /// Blinks now and then. Only for where the user is looking, since it wakes the Mac.
    var blinks = false
    @Environment(\.islandMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @LocalState private var isBlinking = false

    private var moves: Bool { motion?.reduceMotion != true && !reducesMotion }

    var body: some View {
        var pose = PipPose(mood)
        if moves { pose.look(gaze) }
        if isBlinking { pose.blink() }
        let micro = (motion ?? MotionSystem()).spring(.micro)
        let hopSpec = (motion ?? MotionSystem()).spring(.open)
        return PipDrawing(pose: pose, tint: tint, detail: size > 30 && !isTiny)
            .frame(width: size, height: size)
            .animation(moves ? .spring(response: isBlinking ? 0.12 : micro.response * 1.45,
                                       dampingFraction: max(0.55, micro.dampingRatio - 0.10)) : nil, value: pose)
            .keyframeAnimator(initialValue: 0.0, trigger: moves ? beat : 0) { view, hop in
                view.offset(y: -hop * size)
            } keyframes: { _ in
                CubicKeyframe(0.09, duration: 0.09)
                SpringKeyframe(0, duration: 0.4, spring: Spring(duration: hopSpec.response * 0.72, bounce: min(0.6, max(0.15, hopSpec.bounce + 0.2))))
            }
            .task(id: blinks && moves) {
                guard blinks, moves else { return }
                while !Task.isCancelled {
                    guard (try? await Task.sleep(for: .seconds(.random(in: 3...6)))) != nil else { return }
                    isBlinking = true
                    try? await Task.sleep(for: .milliseconds(120))
                    isBlinking = false
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Pip, \(mood.spokenState.lowercased())"))
    }
}

/// Everything about Pip that can move. Lengths are hundredths of its size, and angles are degrees.
struct PipPose: Equatable, VectorArithmetic {
    /// The whole body: how far it leans, how flat it is pressed and how far it stands above the ground.
    var lean = -3.0, squash = 0.0, lift = 0.0
    /// The ear: 0 hangs at ease, less stands up, more droops.
    var ear = 0.0
    /// 1 is an open eye. `arc` bends it into a closed one: up in joy, down in sleep.
    var eye = 1.0, eyeWidth = 1.0, arc = 0.0, eyeTilt = 0.0
    var lookX = 0.0, lookY = 0.0
    /// `mouth` is how wide it is; `smile` bends it, and `gape` opens it.
    var mouth = 0.0, smile = 0.0, gape = 0.0
    var blush = 0.0

    private static let fields: [WritableKeyPath<PipPose, Double>] = [
        \.lean, \.squash, \.lift, \.ear, \.eye, \.eyeWidth, \.arc, \.eyeTilt, \.lookX, \.lookY, \.mouth, \.smile, \.gape, \.blush,
    ]

    init(_ mood: CompanionMood) {
        switch mood {
        case .calm: (mouth, smile) = (0.6, 0.7)
        case .curious: (lean, ear, eye, lookX, lookY, mouth) = (7, -16, 1.12, 0.5, -0.8, 0.3)
        case .dancing: (lean, lift, ear, arc, mouth, smile, blush) = (-9, 3, -12, 1, 0.9, 1, 0.6)
        case .working: (lean, ear, eye, eyeWidth, lookX, lookY) = (5, 6, 0.72, 1.12, 0.35, 0.75)
        case .waiting: (lean, lift, ear, eye, eyeWidth, mouth, gape) = (0, 4, -30, 1.3, 1.18, 0.45, 0.42)
        case .celebrating: (lean, squash, lift, ear, arc, mouth, smile, gape, blush) = (-6, -0.1, 6, -26, 1, 1, 1, 0.75, 1)
        case .startled: (lean, squash, ear, eye, eyeWidth, eyeTilt, mouth, smile) = (-8, 0.08, 34, 0.9, 0.95, -16, 0.7, -0.9)
        case .swallowing: (squash, ear, eye, lookY, mouth, gape) = (-0.12, -24, 1.15, -0.9, 1.3, 1.3)
        case .poked: (squash, ear, arc, mouth, gape) = (0.26, 22, 0.9, 0.5, 0.35)
        case .annoyed: (squash, ear, eye, eyeWidth, eyeTilt, mouth, smile) = (0.1, 26, 0.85, 0.85, 38, 0.8, -0.6)
        case .dizzy: (lean, ear, eye, eyeWidth, eyeTilt, mouth, smile, gape) = (16, 40, 0.8, 0.8, 50, 0.8, -0.4, 0.3)
        case .sleepy: (lean, squash, ear, arc, mouth, gape) = (-6, 0.1, 38, -0.85, 0.3, 0.2)
        }
    }

    /// Eyes that are already on something stay on it.
    mutating func look(_ gaze: CompanionGaze) {
        guard gaze != .center, arc == 0 else { return }
        (lookX, lookY) = (gaze.x, gaze.y)
    }

    mutating func blink() { if arc == 0 { arc = -0.8 } }

    static var zero: PipPose {
        var pose = PipPose(.calm)
        for field in fields { pose[keyPath: field] = 0 }
        return pose
    }

    static func -= (a: inout PipPose, b: PipPose) { a = a - b }
    static func + (a: PipPose, b: PipPose) -> PipPose { fields.reduce(into: a) { $0[keyPath: $1] += b[keyPath: $1] } }
    static func - (a: PipPose, b: PipPose) -> PipPose { fields.reduce(into: a) { $0[keyPath: $1] -= b[keyPath: $1] } }
    mutating func scale(by factor: Double) { for field in Self.fields { self[keyPath: field] *= factor } }
    var magnitudeSquared: Double { Self.fields.reduce(0) { $0 + self[keyPath: $1] * self[keyPath: $1] } }
}

struct PipDrawing: View, Animatable {
    /// How far an ear or a jump may reach out of Pip's own square, as a share of it.
    private static let margin = 0.24

    var pose: PipPose
    let tint: ActivityColor
    let detail: Bool

    var animatableData: PipPose {
        get { pose }
        set { pose = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size.width, margin = size * Self.margin
            Canvas { canvas, _ in
                canvas.translateBy(x: margin, y: margin)
                canvas.scaleBy(x: size / 100, y: size / 100)
                draw(canvas)
            }
            .padding(-margin)
        }
    }

    /// Draws it in a square of 100. It stands on (42, 92).
    func draw(_ canvas: GraphicsContext) {
        var canvas = canvas
        // It leans and flattens around the point it stands on.
        canvas.translateBy(x: 42, y: 92 - pose.lift)
        canvas.rotate(by: .degrees(pose.lean))
        canvas.scaleBy(x: 1 + pose.squash * 0.6, y: 1 - pose.squash)
        canvas.translateBy(x: -42, y: -92)

        let light = LiltStyle.accent(tint.mixed(with: .white, by: 0.38)), base = LiltStyle.accent(tint), deep = LiltStyle.accent(tint.mixed(with: .black, by: 0.34))
        let ink = LiltStyle.accent(tint.mixed(with: .black, by: 0.9))

        var ear = canvas
        ear.translateBy(x: 71, y: 15)
        ear.rotate(by: .degrees(pose.ear))
        var flag = Path()
        flag.move(to: .zero)
        flag.addCurve(to: CGPoint(x: 17, y: 31), control1: CGPoint(x: 1, y: 14), control2: CGPoint(x: 21, y: 14))
        ear.stroke(flag, with: .linearGradient(Gradient(colors: [base, deep]), startPoint: .zero, endPoint: CGPoint(x: 17, y: 31)),
                   style: StrokeStyle(lineWidth: 9.5, lineCap: .round))
        var stem = Path()
        stem.move(to: CGPoint(x: 71, y: 60))
        stem.addLine(to: CGPoint(x: 71, y: 15))
        canvas.stroke(stem, with: .linearGradient(Gradient(colors: [base, light]), startPoint: CGPoint(x: 71, y: 60), endPoint: CGPoint(x: 71, y: 15)),
                      style: StrokeStyle(lineWidth: 9.5, lineCap: .round))

        let head = Path(ellipseIn: CGRect(x: -35, y: -28, width: 70, height: 56))
            .applying(CGAffineTransform(translationX: 42, y: 63).rotated(by: -14 * .pi / 180))
        canvas.fill(head, with: .radialGradient(Gradient(stops: [.init(color: light, location: 0), .init(color: base, location: 0.45), .init(color: deep, location: 1)]),
                                                center: CGPoint(x: 31, y: 47), startRadius: 0, endRadius: 58))
        if detail {
            var shine = canvas
            shine.clip(to: head)
            shine.addFilter(.blur(radius: 2.4))
            shine.fill(Path(ellipseIn: CGRect(x: 15, y: 40, width: 24, height: 9)).applying(CGAffineTransform(translationX: 27, y: 44).rotated(by: -0.42).translatedBy(x: -27, y: -44)),
                       with: .color(.white.opacity(0.55)))
        }
        face(canvas, ink: ink)
    }

    private func face(_ canvas: GraphicsContext, ink: Color) {
        var face = canvas
        face.translateBy(x: 42 + pose.lookX * 7, y: 62 + pose.lookY * 5.5)
        // A small Pip has no room for a mouth, so its eyes are larger.
        let grow = detail ? 1.0 : 1.28
        for side in [-1.0, 1.0] {
            if pose.blush > 0.01, detail {
                var cheek = face
                cheek.addFilter(.blur(radius: 1.6))
                cheek.fill(Path(ellipseIn: CGRect(x: side * 19 - 5, y: 4.5, width: 10, height: 6)), with: .color(Color(red: 1, green: 0.36, blue: 0.42).opacity(0.5 * pose.blush)))
            }
            var eye = face
            // The eye on the side it looks to is a little further round the head.
            eye.translateBy(x: side * 11.5 * grow, y: detail ? -3 : 0)
            eye.rotate(by: .degrees(side * pose.eyeTilt))
            eye.scaleBy(x: grow, y: grow)
            let bend = min(1, abs(pose.arc)), width = 7 * max(0.2, pose.eyeWidth), reach = max(0, 7.6 * pose.eye - width / 2)
            let end = CGPoint(x: 6.4 * bend, y: reach * (1 - bend) + 2.6 * pose.arc), start = CGPoint(x: -end.x, y: -reach * (1 - bend) + 2.6 * pose.arc)
            var line = Path()
            line.move(to: start)
            line.addQuadCurve(to: end, control: CGPoint(x: 0, y: -6.4 * pose.arc))
            eye.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: width + (4.4 - width) * bend, lineCap: .round))
            if detail, bend < 0.4 {
                eye.fill(Path(ellipseIn: CGRect(x: -2.4, y: -reach - 1.2, width: 3, height: 3)), with: .color(.white.opacity(0.9 * (1 - bend * 2.5))))
            }
        }
        guard detail, pose.mouth > 0.05 else { return }
        let half = 5.2 * pose.mouth
        if pose.gape > 0.05 {
            let height = 8.5 * pose.gape
            face.fill(Path(roundedRect: CGRect(x: -half, y: 9 - height * 0.25, width: 2 * half, height: height), cornerRadius: min(half, height / 2)), with: .color(ink))
        } else {
            var lips = Path()
            lips.move(to: CGPoint(x: -half, y: 9.5 - 1.6 * pose.smile))
            lips.addQuadCurve(to: CGPoint(x: half, y: 9.5 - 1.6 * pose.smile), control: CGPoint(x: 0, y: 9.5 + 4.4 * pose.smile))
            face.stroke(lips, with: .color(ink), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
        }
    }
}

extension ActivityColor {
    static let white = ActivityColor(red: 1, green: 1, blue: 1), black = ActivityColor(red: 0, green: 0, blue: 0)

    func mixed(with other: ActivityColor, by share: Double) -> ActivityColor {
        ActivityColor(red: red + (other.red - red) * share, green: green + (other.green - green) * share, blue: blue + (other.blue - blue) * share)
    }
}

extension AgentPhase {
    var mood: CompanionMood {
        switch self {
        case .ready: .calm
        case .thinking: .curious
        case .working: .working
        case .waiting, .calling: .waiting
        case .finished: .celebrating
        case .failed: .startled
        }
    }
}
