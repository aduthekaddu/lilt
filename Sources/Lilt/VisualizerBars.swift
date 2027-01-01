import AppKit
import LiltCore
import QuartzCore
import SwiftUI

/// How the Now Playing bars move.
///
/// Measured on a 60 Hz panel (docs/performance.md): render-server animation (`smooth`) costs the
/// app nothing but adds ~6 points of WindowServer CPU; updates the app commits itself (`ticked`)
/// cost the app ~0.4 mW and WindowServer ~2.3 points at 15 fps, the rate they had then. They run
/// at 24 fps now, which has not been measured. `still` costs nothing.
enum VisualizerMode: String, CaseIterable, Sendable {
    case smooth, ticked, still
}

/// When the ticked bars' display link should exist. It runs only while music is playing, the
/// bars are the ticked kind, and someone could see them (`SeenView`). Pause, still bars, smooth bars
/// and a view off screen or behind the lock screen schedule nothing.
enum VisualizerTicker {
    static func wantsLink(isPlaying: Bool, mode: VisualizerMode, isSeen: Bool) -> Bool {
        isPlaying && isSeen && mode == .ticked
    }
}

struct VisualizerBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: Color
    /// How the bars move to a new tint, so they change colour with the cover.
    var tintEase: TintEase?
    @Environment(\.visualizerMode) private var mode
    @Environment(\.renderMeter) private var meter

    func makeNSView(context: Context) -> VisualizerView { VisualizerView() }

    func updateNSView(_ view: VisualizerView, context: Context) {
        meter?.barsUpdate()
        view.update(isPlaying: isPlaying, color: NSColor(color), mode: mode, tintEase: tintEase)
    }
}

enum TintEase: Equatable {
    /// The same spring as the motion it accompanies.
    case spring(SpringSpec)
    case fade(TimeInterval)

    func animation(keyPath: String) -> CABasicAnimation {
        switch self {
        case .spring(let spec):
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.mass = 1
            animation.stiffness = spec.angularFrequency * spec.angularFrequency
            animation.damping = 2 * spec.dampingRatio * spec.angularFrequency
            animation.duration = animation.settlingDuration
            return animation
        case .fade(let duration):
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return animation
        }
    }
}

/// Four bars that dance while music plays and rest when it does not. Nothing runs while
/// paused, hidden or off screen.
final class VisualizerView: SeenView {
    private var bars: [CALayer] = []
    private var isPlaying = false
    private var color: NSColor = .white
    private var hasColor = false
    private var mode: VisualizerMode = .ticked
    private var link: CADisplayLink?
    var isTicking: Bool { link != nil }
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

    deinit { link?.invalidate() }

    override func layout() {
        super.layout()
        let gap: CGFloat = 2
        let width = max(0, (bounds.width - gap * 3) / 4)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (width + gap) + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
        }
        CATransaction.commit()
        // The bars scale about their centres, so a new size (the island morphing around them)
        // needs no new animations; restarting them every frame of a morph would stutter.
    }

    override func seenChanged() { apply() }

    func update(isPlaying: Bool, color: NSColor, mode: VisualizerMode, tintEase: TintEase?) {
        if color != self.color {
            self.color = color
            recolor(ease: hasColor && window != nil ? tintEase : nil)
        }
        hasColor = true
        guard isPlaying != self.isPlaying || mode != self.mode else { return }
        self.isPlaying = isPlaying
        self.mode = mode
        apply()
    }

    private func recolor(ease: TintEase?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars {
            let from = bar.presentation()?.backgroundColor ?? bar.backgroundColor
            bar.backgroundColor = color.cgColor
            guard let ease, let from else { continue }
            let animation = ease.animation(keyPath: "backgroundColor")
            animation.fromValue = from
            animation.toValue = color.cgColor
            bar.add(animation, forKey: "tint")
        }
        CATransaction.commit()
    }

    private var moving: Bool { isPlaying && isSeen && mode != .still }
    var isDancing: Bool { bars.contains { $0.animation(forKey: "dance") != nil } }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = color.cgColor
            bar.removeAnimation(forKey: "dance")
            if moving, mode == .smooth {
                bar.transform = CATransform3DIdentity
                bar.add(Self.smoothAnimation(i), forKey: "dance")
            } else if moving {
                // `ticked`: start from this moment's height, so a bar left at full height by
                // `smooth` (its model transform is the identity) never shows until the first tick.
                bar.transform = Self.tickedTransform(i, at: CACurrentMediaTime())
            } else {
                bar.transform = CATransform3DMakeScale(1, isPlaying ? Self.stillHeights[i] : Self.rest, 1)
            }
        }
        CATransaction.commit()
        updateTicker()
    }

    /// `ticked`: the app sets the heights ~24 times a second from a display link, one small
    /// committed transaction per step. The link is invalidated as soon as it is no longer wanted,
    /// including on pause, so a paused player does not keep the callback.
    private func updateTicker() {
        let wanted = VisualizerTicker.wantsLink(isPlaying: isPlaying, mode: mode, isSeen: isSeen)
        if wanted, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = FramePace.bars.range()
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
        for (i, bar) in bars.enumerated() { bar.transform = Self.tickedTransform(i, at: t) }
        CATransaction.commit()
    }

    /// Bar `i`'s height in `ticked` mode at media time `t`, blending two incommensurate harmonics
    /// so the bars pulse organically rather than like a metronome.
    private static func tickedTransform(_ i: Int, at t: CFTimeInterval) -> CATransform3D {
        let p1 = (t / (durations[i] * 2) + Double(i) * 0.13).truncatingRemainder(dividingBy: 1)
        let p2 = (t / (durations[i] * 1.27) + Double(i) * 0.37).truncatingRemainder(dividingBy: 1)
        let w1 = 0.5 - 0.5 * cos(p1 * 2 * .pi)
        let w2 = 0.5 - 0.5 * cos(p2 * 2 * .pi)
        let wave = 0.68 * w1 + 0.32 * w2
        return CATransform3DMakeScale(1, rest + (peaks[i] - rest) * CGFloat(wave), 1)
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
