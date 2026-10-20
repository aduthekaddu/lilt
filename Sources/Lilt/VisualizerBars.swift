import AppKit
import QuartzCore
import SwiftUI

/// How the Now Playing bars move.
///
/// Measured on a 60 Hz panel (docs/research/comparison.md): render-server animation (`smooth`)
/// costs the app nothing but adds ~6 points of WindowServer CPU; app-committed updates at
/// ~15 fps (`ticked`) cost the app ~0.4 mW and WindowServer ~2.3 points; `still` costs nothing.
enum VisualizerMode: String, CaseIterable, Sendable {
    case smooth, ticked, still
}

struct VisualizerBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: Color
    @Environment(\.visualizerMode) private var mode

    func makeNSView(context: Context) -> VisualizerView { VisualizerView() }

    func updateNSView(_ view: VisualizerView, context: Context) {
        view.update(isPlaying: isPlaying, color: NSColor(color), mode: mode)
    }
}

/// Four bars that dance while music plays and rest when it does not. Nothing runs while
/// paused, hidden or off screen.
final class VisualizerView: NSView {
    private var bars: [CALayer] = []
    private var isPlaying = false
    private var color: NSColor = .white
    private var mode: VisualizerMode = .ticked
    private var link: CADisplayLink?
    private static let durations: [CFTimeInterval] = [0.48, 0.37, 0.56, 0.42]
    private static let peaks: [CGFloat] = [0.95, 0.7, 1.0, 0.6]
    private static let stillHeights: [CGFloat] = [0.55, 0.85, 0.65, 0.4]
    private static let rest: CGFloat = 0.22

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<4 {
            let bar = CALayer()
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let gap: CGFloat = 2
        let width = (bounds.width - gap * 3) / 4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (width + gap) + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
        apply()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    func update(isPlaying: Bool, color: NSColor, mode: VisualizerMode) {
        guard isPlaying != self.isPlaying || color != self.color || mode != self.mode else { return }
        self.isPlaying = isPlaying
        self.color = color
        self.mode = mode
        apply()
    }

    private var moving: Bool { isPlaying && window != nil && mode != .still }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = color.cgColor
            bar.removeAllAnimations()
            if moving, mode == .smooth {
                bar.transform = CATransform3DIdentity
                bar.add(Self.smoothAnimation(i), forKey: "dance")
            } else if !moving {
                bar.transform = CATransform3DMakeScale(1, isPlaying ? Self.stillHeights[i] : Self.rest, 1)
            }
        }
        CATransaction.commit()
        updateTicker()
    }

    /// `ticked`: the app sets the heights ~15 times a second from a display link, one small
    /// committed transaction per step.
    private func updateTicker() {
        let wanted = moving && mode == .ticked
        if wanted, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !wanted, let link {
            link.invalidate()
            self.link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = link.targetTimestamp
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let phase = (t / (Self.durations[i] * 2) + Double(i) * 0.13).truncatingRemainder(dividingBy: 1)
            let wave = 0.5 - 0.5 * cos(phase * 2 * .pi)
            bar.transform = CATransform3DMakeScale(1, Self.rest + (Self.peaks[i] - Self.rest) * CGFloat(wave), 1)
        }
        CATransaction.commit()
    }

    private static func smoothAnimation(_ i: Int) -> CAAnimation {
        let animation = CABasicAnimation(keyPath: "transform.scale.y")
        animation.fromValue = rest
        animation.toValue = peaks[i]
        animation.duration = durations[i]
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.timeOffset = Double(i) * 0.13
        return animation
    }
}

private struct VisualizerModeKey: EnvironmentKey {
    static let defaultValue: VisualizerMode = .ticked
}

extension EnvironmentValues {
    var visualizerMode: VisualizerMode {
        get { self[VisualizerModeKey.self] }
        set { self[VisualizerModeKey.self] = newValue }
    }
}
