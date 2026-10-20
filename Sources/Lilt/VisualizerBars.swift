import AppKit
import QuartzCore
import SwiftUI

/// Four bars that dance while music plays. The motion runs as Core Animation repeat
/// animations in the render server at a capped frame rate: the app process does no work per
/// frame, and nothing animates at all while paused or hidden.
struct VisualizerBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: Color

    func makeNSView(context: Context) -> VisualizerView { VisualizerView() }

    func updateNSView(_ view: VisualizerView, context: Context) {
        view.update(isPlaying: isPlaying, color: NSColor(color))
    }
}

final class VisualizerView: NSView {
    private var bars: [CALayer] = []
    private var isPlaying = false
    private var color: NSColor = .white
    private static let count = 4
    private static let durations: [CFTimeInterval] = [0.48, 0.37, 0.56, 0.42]
    private static let peaks: [CGFloat] = [0.95, 0.7, 1.0, 0.6]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<Self.count {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.cornerRadius = 1.25
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let gap: CGFloat = 2
        let width = (bounds.width - gap * CGFloat(Self.count - 1)) / CGFloat(Self.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (width + gap) + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
        applyAnimations()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAnimations()
    }

    func update(isPlaying: Bool, color: NSColor) {
        let changed = isPlaying != self.isPlaying || color != self.color
        self.isPlaying = isPlaying
        self.color = color
        if changed { applyAnimations() }
    }

    private func applyAnimations() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = color.cgColor
            bar.removeAllAnimations()
            if isPlaying, window != nil {
                let animation = CABasicAnimation(keyPath: "transform.scale.y")
                animation.fromValue = 0.22
                animation.toValue = Self.peaks[i]
                animation.duration = Self.durations[i]
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.timeOffset = Double(i) * 0.13
                // Bars this small read as smooth well below the display rate.
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                bar.add(animation, forKey: "dance")
                bar.transform = CATransform3DIdentity
            } else {
                bar.transform = CATransform3DMakeScale(1, 0.22, 1)
            }
        }
        CATransaction.commit()
    }
}
