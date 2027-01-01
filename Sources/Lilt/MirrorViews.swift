import AppKit
import LiltCore
import SwiftUI

/// The camera mirror: a picture that fills the page, behind the blades of a shutter that open with the first one.
struct MirrorExpanded: View {
    let activity: Activity
    let content: MirrorContent
    @LocalState private var isHovered = false
    @Environment(\.mirror) private var stage
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    /// The gallery has no pointer to put on it.
    init(activity: Activity, content: MirrorContent, isUnderPointer: Bool = false) {
        (self.activity, self.content) = (activity, content)
        _isHovered = LocalState(initialValue: isUnderPointer)
    }

    private var isOpen: Bool { if case .open = content.sight { true } else { false } }
    private var system: MotionSystem { motion ?? MotionSystem() }

    var body: some View {
        // Its corners go around the same middle as the island's.
        let frame = RoundedRectangle(cornerRadius: 32 - openSize.scale(IslandLayout.mirrorInset), style: .continuous)
        ZStack {
            Color.black
            if let picture = stage?.picture {
                MirrorPicture(layer: picture, isTurned: stage?.showsAsOthersSee == true)
            }
            MirrorShutter(openness: isOpen ? 1 : 0, fades: system.reduceMotion)
                .animation(.spring(response: system.spring(.flip).response * 1.2, dampingFraction: 1), value: isOpen)
            MirrorWords(activity: activity, content: content)
            if isOpen { MirrorControls(content: content, isHovered: isHovered).transition(.islandFade(system)) }
        }
        .clipShape(frame)
        .overlay { frame.strokeBorder(Color.white.opacity(0.10), lineWidth: 1) }
        .contentShape(frame)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: system.hoverDuration * 1.5), value: isHovered)
        .padding(.horizontal, openSize.scale(IslandLayout.mirrorInset - IslandLayout.pageInset))
        .padding(.bottom, openSize.scale(IslandLayout.mirrorInset - IslandLayout.pageBottom))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(content.spoken))
    }
}

// MARK: - The shutter

/// The blades of a lens, closed up to a small opening in the middle or wide open.
private struct MirrorShutter: View, Animatable {
    /// 0 is closed, 1 is out of sight.
    var openness: Double
    /// With Reduce Motion the blades stand still and fade.
    let fades: Bool
    @Environment(\.islandOpenSize) private var openSize

    var animatableData: Double {
        get { openness }
        set { openness = newValue }
    }

    static let blades = 8
    /// How far the corners of the opening are from the middle while it is closed.
    static let opening = 31.0

    var body: some View {
        if openness < 0.999 {
            Canvas { context, size in draw(in: &context, size) }
                .opacity(fades ? 1 - openness : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func draw(in context: inout GraphicsContext, _ size: CGSize) {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2), count = Self.blades, share = fades ? 0 : max(0, openness)
        // Open, the edges are just past the corners of the picture.
        let wide = hypot(size.width, size.height) / 2 / cos(.pi / Double(count)) + 2, closed = openSize.scale(Self.opening)
        let radius = closed + (wide - closed) * share, turn = -Double.pi / 2 + share * 1.1
        let corners = (0...count).map { CGPoint(x: middle.x + radius * cos(turn + 2 * .pi * Double($0) / Double(count)), y: middle.y + radius * sin(turn + 2 * .pi * Double($0) / Double(count))) }
        let reach = 2 * hypot(size.width, size.height), fan = 2 * Double.pi / Double(count)
        for index in 0..<count {
            // Each blade lies between two edges of the opening, both of them drawn out to the frame.
            let corner = corners[index + 1], start = atan2(corner.y - corners[index].y, corner.x - corners[index].x)
            func far(_ angle: Double) -> CGPoint { CGPoint(x: corner.x + reach * cos(angle), y: corner.y + reach * sin(angle)) }
            var blade = Path()
            blade.move(to: corner)
            for step in 0...4 { blade.addLine(to: far(start + fan * Double(step) / 4)) }
            blade.closeSubpath()
            // Light falls on the edge that lies on top, and is gone where the next blade covers this one.
            let light = Gradient(stops: [.init(color: Color(white: 0.17), location: 0), .init(color: Color(white: 0.095), location: fan / (2 * .pi) * 0.35),
                                         .init(color: Color(white: 0.055), location: fan / (2 * .pi)), .init(color: Color(white: 0.055), location: 1)])
            context.fill(blade, with: .conicGradient(light, center: corner, angle: .radians(start)))
            var edge = Path()
            edge.move(to: corner)
            edge.addLine(to: far(start))
            context.stroke(edge, with: .color(.white.opacity(0.13)), lineWidth: 0.75)
        }
    }
}

/// What stands on the closed shutter: the button that opens it, or why it stays closed.
private struct MirrorWords: View {
    let activity: Activity
    let content: MirrorContent
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        ZStack {
            switch content.sight {
            case .shut: MirrorLensButton(activity: activity)
            case .opening: LensMark(isStarting: true)
            case .open: EmptyView()
            case .asking, .fault: words
            }
        }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).pageSwap.enter), value: content.sight)
    }

    private var words: some View {
        VStack(spacing: openSize.scale(4)) {
            Image(systemName: symbol).font(.system(size: openSize.scale(19), weight: .medium)).foregroundStyle(LiltStyle.secondary)
                .frame(height: openSize.scale(28))
                .accessibilityHidden(true)
            Text(content.words?.title ?? "").font(.system(size: openSize.scale(14), weight: .semibold)).foregroundStyle(LiltStyle.primary)
            Text(content.words?.detail ?? "").font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary)
            HStack(spacing: openSize.scale(8)) { ForEach(activity.actions) { ActionButton(activityID: activity.id, action: $0).fixedSize() } }
                .padding(.top, activity.actions.isEmpty ? 0 : openSize.scale(8))
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, openSize.scale(40))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Words are not to be read through the edges of the blades.
        .background(RadialGradient(colors: [.black.opacity(0.9), .black.opacity(0.55)], center: .center, startRadius: openSize.scale(70), endRadius: openSize.scale(210)))
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch content.sight {
        case .asking: "questionmark.circle"
        case .fault(.refused), .fault(.restricted): "hand.raised.fill"
        default: "video.slash.fill"
        }
    }
}

/// The opening between the blades. All of the shutter takes the click.
private struct MirrorLensButton: View {
    let activity: Activity
    @LocalState private var isHovered = false
    @Environment(\.islandActions) private var actions
    @Environment(\.selectedControl) private var selected
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private var action: ActivityAction { MirrorContent.look }

    var body: some View {
        Button { actions?.performAction(activity.id, action.id) } label: {
            ZStack {
                LensMark(isStarting: false, isLit: isHovered)
                    .overlay { if selected == .action(action.id) { Circle().strokeBorder(LiltStyle.primary, lineWidth: 2).padding(openSize.scale(3)) } }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text(action.title).font(.system(size: openSize.scale(12), weight: .semibold)).foregroundStyle(isHovered ? LiltStyle.primary : LiltStyle.secondary)
                        .padding(.horizontal, openSize.scale(10)).frame(height: openSize.scale(22))
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(.bottom, openSize.scale(14))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(LensPress())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isHovered)
        .accessibilityLabel(Text(action.title))
        .accessibilityHint(Text("Shows you as in a mirror. The camera goes off when you leave this page."))
        .transition(.opacity)
    }

    private struct LensPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.modifier(PressDip(isPressed: configuration.isPressed, scale: 0.985))
        }
    }
}

/// The glass behind the opening, with a camera in it. While the camera starts, the light beside a real one is on too.
private struct LensMark: View {
    let isStarting: Bool
    var isLit = false
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let side = openSize.scale(2 * MirrorShutter.opening * cos(.pi / Double(MirrorShutter.blades)))
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red: 0.10, green: 0.13, blue: 0.22), .black], center: UnitPoint(x: 0.38, y: 0.30), startRadius: 0, endRadius: side * 0.6))
            Circle().strokeBorder(Color.white.opacity(isLit ? 0.34 : 0.14), lineWidth: 1)
            Image(systemName: "camera.fill").font(.system(size: openSize.scale(17), weight: .semibold))
                .foregroundStyle(isStarting ? LiltStyle.charging : LiltStyle.primary.opacity(isLit ? 1 : 0.85))
        }
        .frame(width: side, height: side)
        .transition(.opacity)
        .accessibilityHidden(!isStarting)
        .accessibilityLabel(Text("The camera starts"))
    }
}

// MARK: - The picture

/// The camera's own layer. macOS draws it without waking Lilt for each picture.
private struct MirrorPicture: NSViewRepresentable {
    let layer: CALayer
    let isTurned: Bool
    @Environment(\.islandMotion) private var motion

    func makeNSView(context: Context) -> MirrorPictureView { MirrorPictureView() }

    func updateNSView(_ view: MirrorPictureView, context: Context) {
        view.show(layer, isTurned: isTurned, motion: motion ?? MotionSystem())
    }
}

final class MirrorPictureView: NSView {
    /// Turns over. The picture in it is the one or the other way round, so nothing is left to turn once it is still.
    private let leaf = CALayer()
    private var picture: CALayer?
    private var isTurned = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        // Seen from as far away as it is wide, a picture that turns over comes forward at one side.
        var view = CATransform3DIdentity
        view.m34 = -1 / 900
        layer?.sublayerTransform = view
        layer?.addSublayer(leaf)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The frame around it says what it shows. A click closes the island, as elsewhere on a page.
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ new: CALayer, isTurned turned: Bool, motion: MotionSystem) {
        if picture !== new {
            picture?.removeFromSuperlayer()
            picture = new
            leaf.addSublayer(new)
            needsLayout = true
        }
        guard turned != isTurned else { return }
        isTurned = turned
        place()
        guard !motion.reduceMotion else { return }
        let spec = motion.spring(.flip), turn = CASpringAnimation(keyPath: "transform.rotation.y")
        // The same spring as everywhere, in Core Animation's words.
        (turn.mass, turn.stiffness, turn.damping) = (1, pow(spec.angularFrequency, 2), 2 * spec.dampingRatio * spec.angularFrequency)
        // It starts as it was: half a turn swaps left and right, and the picture has just been swapped.
        (turn.fromValue, turn.toValue, turn.duration) = (turned ? -Double.pi : Double.pi, 0, turn.settlingDuration)
        leaf.add(turn, forKey: "turn")
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        guard let picture else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leaf.frame = bounds
        picture.transform = CATransform3DIdentity
        picture.frame = leaf.bounds
        // What others see is the other way round.
        picture.transform = CATransform3DMakeScale(isTurned ? -1 : 1, 1, 1)
        CATransaction.commit()
    }
}

// MARK: - On the picture

/// Which camera it is and which way round, while the pointer is on the picture, and what the user should know without.
private struct MirrorControls: View {
    let content: MirrorContent
    let isHovered: Bool
    @Environment(\.mirror) private var stage
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    private var isTurned: Bool { stage?.showsAsOthersSee == true }

    var body: some View {
        VStack(alignment: .leading, spacing: openSize.scale(6)) {
            if content.isShared {
                MirrorNote(symbol: "video.fill", words: "Also on in another app, so its light stays on after this")
            }
            Spacer(minLength: 0)
            HStack(spacing: openSize.scale(8)) {
                if content.cameras.count > 1, case .open(let camera) = content.sight {
                    Button { actions?.showCameraMenu() } label: {
                        HStack(spacing: openSize.scale(5)) {
                            Image(systemName: camera.symbol)
                            Text(camera.name).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: openSize.scale(8), weight: .bold)).foregroundStyle(LiltStyle.secondary)
                        }
                        .frame(maxWidth: openSize.scale(230))
                        .fixedSize()
                    }
                    .buttonStyle(MirrorButtonStyle())
                    .help("Choose another camera")
                    .accessibilityLabel(Text("Camera: \(camera.name)"))
                    .opacity(isHovered ? 1 : 0)
                }
                Spacer(minLength: 0)
                Button { stage?.showsAsOthersSee.toggle() } label: {
                    HStack(spacing: openSize.scale(5)) {
                        Image(systemName: isTurned ? "person.2.fill" : "arrow.left.and.right.righttriangle.left.righttriangle.right.fill")
                        if isTurned { Text("As others see you") }
                    }
                }
                .buttonStyle(MirrorButtonStyle())
                .help(isTurned ? "Back to a mirror" : "Show what others see, with words the right way round")
                .accessibilityLabel(Text("As others see you"))
                .accessibilityAddTraits(isTurned ? .isSelected : [])
                // Turned around it is no mirror any more, which has to be said.
                .opacity(isHovered || isTurned ? 1 : 0)
            }
        }
        .padding(openSize.scale(10))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct MirrorNote: View {
    let symbol: String
    let words: String
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(5)) {
            Image(systemName: symbol).foregroundStyle(LiltStyle.charging)
            Text(words).foregroundStyle(LiltStyle.primary)
        }
        .font(.system(size: openSize.scale(11), weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, openSize.scale(9)).frame(height: openSize.scale(22))
        .background(Capsule().fill(Color.black.opacity(0.58)))
        .accessibilityElement(children: .combine)
    }
}

/// Dark enough to be read on any picture.
private struct MirrorButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @LocalState private var isHovered = false
        @Environment(\.islandOpenSize) private var openSize
        @Environment(\.islandMotion) private var motion

        var body: some View {
            configuration.label
                .font(.system(size: openSize.scale(11.5), weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
                .padding(.horizontal, openSize.scale(10)).frame(height: openSize.scale(26))
                .background(Capsule().fill(Color.black.opacity(0.58)).overlay(Capsule().fill(Color.white.opacity(isHovered ? 0.14 : 0))))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .contentShape(Capsule())
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.94))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}
