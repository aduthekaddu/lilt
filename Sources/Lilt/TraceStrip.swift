import AppKit
import LiltCore
import SwiftUI

/// The last minute of a meter as a line that flows to the left. The window server moves it, so between two
/// readings it costs the app nothing.
struct TraceStrip: NSViewRepresentable {
    /// From 0 to 1, oldest first.
    let values: [Double]
    /// Goes up with every reading.
    let count: Int
    let color: Color
    /// High values are a strain, so the line turns warm towards the top.
    var warms = true
    @Environment(\.islandMotion) private var motion

    func makeNSView(context: Context) -> TraceView { TraceView() }

    func updateNSView(_ view: TraceView, context: Context) {
        view.show(TraceView.Trace(values: values, count: count, color: NSColor(color), warms: warms, flows: motion?.reduceMotion != true))
    }
}

final class TraceView: SeenView {
    struct Trace: Equatable {
        var values: [Double] = []
        var count = 0
        var color = NSColor.white
        var warms = true
        var flows = true
    }

    private var trace = Trace()
    private let ink = CAGradientLayer(), wash = CAGradientLayer()
    private let line = CAShapeLayer(), area = CAShapeLayer()
    private let fade = CAGradientLayer()
    /// What the line stands on, so the first seconds already look like a minute that fills up.
    private let ground = CALayer()
    private static let lineWidth: CGFloat = 1.5

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        line.fillColor = nil
        line.strokeColor = .white
        line.lineWidth = Self.lineWidth
        line.lineJoin = .round
        line.lineCap = .round
        area.fillColor = .white
        ink.mask = line
        wash.mask = area
        // The oldest seconds dissolve rather than being cut off.
        fade.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 0.35, y: 0.5))
        for part in [wash, ink] {
            (part.startPoint, part.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
            layer?.addSublayer(part)
        }
        ground.backgroundColor = CGColor(gray: 1, alpha: 0.12)
        layer?.insertSublayer(ground, at: 0)
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// VoiceOver reads the figure beside it.
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ new: Trace) {
        guard new != trace else { return }
        let isNewReading = new.count != trace.count
        trace = new
        draw(flows: isNewReading)
    }

    override func layout() {
        super.layout()
        draw(flows: false)
    }

    override func seenChanged() { if !isSeen { [line, area].forEach { $0.removeAnimation(forKey: "flow") } } }

    private func draw(flows: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let warm = NSColor(LiltStyle.timer), hot = NSColor(LiltStyle.warning)
        // From the bottom up. The first layer is flipped with the view, the gradient is not.
        ink.colors = (trace.warms ? [trace.color, trace.color, warm, hot] : [trace.color, trace.color]).map(\.cgColor)
        ink.locations = trace.warms ? [0, 0.62, 0.84, 1] : [0, 1]
        // Strong already at a third of the height, or a low line would have no colour under it.
        wash.colors = [0.03, 0.30, 0.42].map { trace.color.withAlphaComponent($0).cgColor }
        wash.locations = [0, 0.35, 1]
        for part in [ink, wash, fade, line, area] as [CALayer] { part.frame = bounds }
        ground.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 2))
        let step = bounds.width / CGFloat(VitalsTrace.capacity - 1)
        let path = Self.path(of: trace.values, in: bounds.insetBy(dx: 0, dy: Self.lineWidth / 2), step: step)
        line.path = path
        let filled = path.mutableCopy() ?? CGMutablePath()
        if !path.isEmpty {
            filled.addLine(to: CGPoint(x: path.currentPoint.x, y: 0))
            filled.addLine(to: CGPoint(x: bounds.width - CGFloat(max(0, trace.values.count - 1)) * step, y: 0))
            filled.closeSubpath()
        }
        area.path = filled
        guard flows, trace.flows, isSeen else { return }
        let flow = CABasicAnimation(keyPath: "transform.translation.x")
        (flow.fromValue, flow.toValue, flow.duration) = (step, 0, 1)
        // A point and a half a second: more pictures would show nothing more.
        flow.preferredFrameRateRange = FramePace.trace.range()
        for part in [line, area] { part.add(flow, forKey: "flow") }
    }

    /// The newest value is at the right edge. The curve goes through the middles between the values, so it never
    /// swings above or below them.
    static func path(of values: [Double], in bounds: CGRect, step: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard values.count > 1 else { return path }
        let points = values.enumerated().map { index, value in
            CGPoint(x: bounds.maxX - CGFloat(values.count - 1 - index) * step, y: bounds.minY + min(1, max(0, value)) * bounds.height)
        }
        path.move(to: points[0])
        for (a, b) in zip(points, points.dropFirst()) {
            path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}
