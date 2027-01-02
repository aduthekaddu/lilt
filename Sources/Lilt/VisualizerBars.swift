import AppKit
import LiltCore
import QuartzCore
import SwiftUI

/// How the Now Playing bars move.
///
/// Measured on a 60 Hz panel (docs/performance.md): render-server animation (`smooth`) costs the
/// app nothing but adds ~6 points of WindowServer CPU; updates the app commits itself (`ticked`)
/// cost the app ~0.4 mW and WindowServer ~2.3 points at 15 fps, the rate they had then. They run
/// at 24 fps now, which has not been measured. `still` costs nothing. `live` bars are moved by the app
/// too, and what they show is the sound itself (`SoundListener`).
enum VisualizerMode: String, CaseIterable, Sendable {
    case smooth, ticked, live, still
}

/// When the ticked bars' display link should exist. It runs only while music is playing, the
/// app moves the bars itself, and someone could see them (`SeenView`). Pause, still bars, smooth bars
/// and a view off screen or behind the lock screen schedule nothing, and neither do live bars in a
/// passage of silence.
enum VisualizerTicker {
    static func wantsLink(isPlaying: Bool, mode: VisualizerMode, isSeen: Bool, isQuiet: Bool = false) -> Bool {
        isPlaying && isSeen && (mode == .ticked || mode == .live && !isQuiet)
    }
}

struct VisualizerBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: Color
    /// How the bars move to a new tint, so they change colour with the cover.
    var tintEase: TintEase?
    /// The app that plays, whose sound live bars follow, and what it plays.
    var player: String?
    var song: String?
    @Environment(\.visualizerMode) private var mode
    @Environment(\.soundListener) private var listener
    @Environment(\.renderMeter) private var meter

    func makeNSView(context: Context) -> VisualizerView { VisualizerView() }

    func updateNSView(_ view: VisualizerView, context: Context) {
        meter?.barsUpdate()
        view.update(isPlaying: isPlaying, color: NSColor(color), mode: mode, tintEase: tintEase, player: player, song: song, listener: listener)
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
final class VisualizerView: SeenView, SoundFollower {
    private var bars: [CALayer] = []
    private var isPlaying = false
    private var color: NSColor = .white
    private var hasColor = false
    private var mode: VisualizerMode = .ticked
    private var link: CADisplayLink?
    var isTicking: Bool { link != nil }
    private var player: String?
    private var song: String?
    private var listener: SoundListener?
    /// How much of their movement live bars make up: all of it while nothing can be heard. They go over to the
    /// music and back in a moment rather than with a jump.
    private var madeUp = 1.0
    private var lastTick: CFTimeInterval?
    /// How tall the live bars stand, as they were last drawn.
    private var drawn: [CGFloat] = []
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

    deinit {
        link?.invalidate()
        if wasFollowing { MainActor.assumeIsolated { [listener, id = ObjectIdentifier(self)] in listener?.leave(id) } }
    }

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

    func update(isPlaying: Bool, color: NSColor, mode: VisualizerMode, tintEase: TintEase?, player: String? = nil, song: String? = nil, listener: SoundListener? = nil) {
        if color != self.color {
            self.color = color
            recolor(ease: hasColor && window != nil ? tintEase : nil)
        }
        hasColor = true
        if song != self.song {
            self.song = song
            if wasFollowing { listener?.songChanged() }
        }
        guard isPlaying != self.isPlaying || mode != self.mode || player != self.player || listener !== self.listener else { return }
        let isSame = isPlaying == self.isPlaying && mode == self.mode && listener === self.listener
        if listener !== self.listener {
            self.listener?.leave(ObjectIdentifier(self))
            wasFollowing = false
        }
        self.isPlaying = isPlaying
        self.mode = mode
        self.player = player
        self.listener = listener
        // Another player, and the same bars.
        if isSame, wasFollowing { listener?.join(self, player: player) } else { apply() }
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
    private var follows: Bool { moving && mode == .live && listener != nil }
    private var wasFollowing = false
    var isDancing: Bool { bars.contains { $0.animation(forKey: "dance") != nil } }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.backgroundColor = color.cgColor
            bar.removeAnimation(forKey: "dance")
            bar.removeAnimation(forKey: "settle")
            if moving, mode == .smooth {
                bar.transform = CATransform3DIdentity
                bar.add(Self.smoothAnimation(i), forKey: "dance")
            } else if moving, mode == .ticked {
                // Start from this moment's height, so a bar left at full height by `smooth` (its
                // model transform is the identity) never shows until the first tick.
                bar.transform = Self.transform(Self.madeUpHeight(i, at: CACurrentMediaTime()))
            } else if !moving || !wasFollowing {
                let from = bar.presentation()?.transform ?? bar.transform
                bar.transform = Self.transform(isPlaying && !moving ? Self.stillHeights[i] : Self.rest)
                settle(bar, from: from)
            }
        }
        CATransaction.commit()
        drawn = []
        follow()
        updateTicker()
    }

    /// Bars that stop sink to rest. The window server moves them, so the app is done at once.
    private func settle(_ bar: CALayer, from: CATransform3D) {
        guard isSeen, mode != .still, abs(from.m22 - bar.transform.m22) > 0.02 else { return }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = from
        animation.duration = 0.28
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        bar.add(animation, forKey: "settle")
    }

    /// Live bars that move and can be seen listen. All others do not.
    private func follow() {
        guard follows != wasFollowing else { return }
        wasFollowing = follows
        lastTick = nil
        if follows {
            madeUp = listener?.isDeaf == true ? 1 : 0
            listener?.join(self, player: player)
        } else {
            listener?.leave(ObjectIdentifier(self))
        }
    }

    /// The music is back after a silence, or can no longer be heard.
    func soundChanged() { updateTicker() }

    /// The app sets the heights from a display link, one small committed transaction per step: ~24
    /// times a second for bars that only look alive, and 30 for those that follow a beat. The link is
    /// invalidated as soon as it is no longer wanted, including on pause, so a paused player does not
    /// keep the callback.
    private func updateTicker() {
        let wanted = VisualizerTicker.wantsLink(isPlaying: isPlaying, mode: mode, isSeen: isSeen, isQuiet: follows && listener?.isQuiet == true)
        if wanted, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !wanted, let link {
            link.invalidate()
            self.link = nil
        }
        self.link?.preferredFrameRateRange = (mode == .live ? FramePace.beat : .bars).range()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = link.targetTimestamp
        let heights = mode == .live ? liveHeights(at: t) : bars.indices.map { Self.madeUpHeight($0, at: t) }
        // A change that nobody can see is no reason for the window server to draw.
        let finest = 0.5 / max(1, bounds.height * (window?.backingScaleFactor ?? 2))
        if drawn.count != heights.count || zip(drawn, heights).contains(where: { abs($0 - $1) >= finest }) {
            drawn = heights
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (bar, height) in zip(bars, heights) { bar.transform = Self.transform(height) }
            CATransaction.commit()
        }
        if mode == .live, listener?.isQuiet == true { updateTicker() }
    }

    /// What is heard at media time `t`, or a movement of their own while nothing can be.
    private func liveHeights(at t: CFTimeInterval) -> [CGFloat] {
        let heard = listener?.heights(at: t), step = min(1, max(0, t - (lastTick ?? t)) / 0.3)
        lastTick = t
        madeUp = min(1, max(0, madeUp + (heard == nil ? step : -step)))
        return bars.indices.map { i in
            let live = Self.rest + (1 - Self.rest) * CGFloat(heard?[i] ?? 0)
            return madeUp == 0 ? live : live + (Self.madeUpHeight(i, at: t) - live) * madeUp
        }
    }

    private static func transform(_ height: CGFloat) -> CATransform3D { CATransform3DMakeScale(1, height, 1) }

    /// Bar `i`'s height at media time `t` when it only looks alive, blending two incommensurate harmonics
    /// so the bars pulse organically rather than like a metronome.
    private static func madeUpHeight(_ i: Int, at t: CFTimeInterval) -> CGFloat {
        let p1 = (t / (durations[i] * 2) + Double(i) * 0.13).truncatingRemainder(dividingBy: 1)
        let p2 = (t / (durations[i] * 1.27) + Double(i) * 0.37).truncatingRemainder(dividingBy: 1)
        let w1 = 0.5 - 0.5 * cos(p1 * 2 * .pi)
        let w2 = 0.5 - 0.5 * cos(p2 * 2 * .pi)
        let wave = 0.68 * w1 + 0.32 * w2
        return rest + (peaks[i] - rest) * CGFloat(wave)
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

private struct SoundListenerKey: EnvironmentKey {
    static let defaultValue: SoundListener? = nil
}

extension EnvironmentValues {
    /// What live bars listen to.
    var soundListener: SoundListener? {
        get { self[SoundListenerKey.self] }
        set { self[SoundListenerKey.self] = newValue }
    }

    var visualizerMode: VisualizerMode {
        get { self[VisualizerModeKey.self] }
        set { self[VisualizerModeKey.self] = newValue }
    }
}
