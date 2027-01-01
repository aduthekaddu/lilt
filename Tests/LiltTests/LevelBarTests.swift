import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The HUD's bar as it is drawn, frame by frame: hosted in a window that is never ordered front
/// and measured from its pixels while it moves.
///
/// SwiftUI animates on the wall clock, so a stalled main thread can skip a whole movement. Tests
/// that need to see one repeat it until they do, a few times at most. Measuring takes main thread
/// time, so one bar runs at a time and leaves room for the other suites' deadlines.
@MainActor
@Suite("Level bar", .serialized)
struct LevelBarTests {
    private static let width: CGFloat = 160
    /// The bar settles well inside this, on every preset.
    private static let settle: TimeInterval = 0.6
    private static let rounds = 20

    private static func volume(_ level: Double, muted: Bool = false, stretch: HUDStretch? = nil) -> HUDState {
        HUDState(kind: .volume, level: level, isMuted: muted, stretch: stretch)
    }

    @Test func muteAndUnmuteGlide() async {
        let bar = HostedBar(Self.volume(0.5), width: Self.width)
        defer { bar.close() }
        #expect(await bar.settles(at: 80))
        for muted in [true, false] {
            // From the first to the last frame seen on the way: a slow Mac draws few, but as far apart.
            var glide: TimeInterval = 0
            for _ in 1...Self.rounds where glide < 0.04 {
                await bar.show(Self.volume(0.5, muted: !muted), for: Self.settle)
                let between = await bar.show(Self.volume(0.5, muted: muted), for: Self.settle)
                    .filter { $0.length > 8 && $0.length < 72 }.map(\.time)
                glide = (between.last ?? 0) - (between.first ?? 0)
            }
            #expect(glide >= 0.04, "The bar jumped when \(muted ? "muted" : "unmuted").")
            #expect(await bar.settles(at: muted ? 0 : 80))
        }
    }

    @Test(arguments: MotionPreset.all) func theFillNeverLeavesItsTrack(preset: MotionPreset) async {
        let bar = HostedBar(Self.volume(0), width: Self.width, motion: MotionSystem(preset: preset))
        defer { bar.close() }
        let frames = await bar.show(Self.volume(1), for: Self.settle)
        let reach = frames.map(\.end).max() ?? 0
        #expect(reach <= Self.width + 0.3, "The fill ran \(reach - Self.width) pt past its track.")
        #expect(await bar.settles(at: Self.width))
    }

    /// The fill passes its target by the overshoot of the preset's `hud` spring.
    @Test func theBarMovesOnTheHUDSpring() async {
        let motion = MotionSystem(preset: .lively)
        let bar = HostedBar(Self.volume(0.25), width: Self.width, motion: motion)
        defer { bar.close() }
        let expected = 80 * motion.spring(.hud).overshoot
        var overshoot: CGFloat = 0
        for _ in 1...Self.rounds where overshoot < expected - 1 {
            await bar.show(Self.volume(0.25), for: Self.settle)
            overshoot = await bar.show(Self.volume(0.75), for: Self.settle).map(\.end).max()! - 120
        }
        #expect(abs(overshoot - expected) <= 1, "Passed its target by \(overshoot) pt, not \(expected).")
    }

    /// A key held against the limit repeats. The bar stays out until the last repeat, then returns.
    @Test func aKeyHeldAgainstTheLimitHoldsTheStretch() async {
        let bar = HostedBar(Self.volume(1), width: Self.width)
        defer { bar.close() }
        let full = Self.width + CGFloat(HUDStretch.distance)
        var looks = 0
        // On a Mac with little time to spare the bar sees many presses late, also when they are planned closer together
        // than those of a real key. Only frames in which it saw every press in time say something about a held key.
        for press in 1...1000 where looks < 20 {
            for frame in await bar.show(Self.volume(1, stretch: HUDStretch(direction: .up, serial: press)), for: 0.05) {
                // The first presses bring the bar out, and take longer than one press alone holds it there.
                guard bar.held(at: frame.time) > HUDStretch.hold + 0.03 else { continue }
                looks += 1
                #expect(frame.end > full - 1, "The bar fell back to \(frame.end - Self.width) pt between repeats.")
            }
        }
        #expect(looks >= 20, "The key was never held.")
        #expect(await bar.settles(at: Self.width), "The stretch stayed out.")
    }

    @Test func theStretchReturnsWhenTheLevelMovesOffTheLimit() async {
        let bar = HostedBar(Self.volume(1), width: Self.width)
        defer { bar.close() }
        await bar.show(Self.volume(1, stretch: HUDStretch(direction: .up, serial: 1)), for: 0.05)
        await bar.show(Self.volume(0.5), for: 0)
        #expect(await bar.settles(at: 80))
        #expect(bar.frame.track == Self.width)
    }

    @Test func reduceMotionSetsTheLevelAtOnce() async {
        let bar = HostedBar(Self.volume(0.25), width: Self.width, motion: MotionSystem(reduceMotion: true))
        defer { bar.close() }
        #expect(await bar.settles(at: 40))
        let ends = await bar.show(Self.volume(0.75), for: Self.settle).map(\.end)
        #expect(ends.allSatisfy { abs($0 - 40) < 0.3 || abs($0 - 120) < 0.3 }, "Seen on the way: \(ends.prefix(6)).")
        #expect(await bar.settles(at: 120))
    }

    @Test func reduceMotionKeepsTheBarFromStretching() async {
        let bar = HostedBar(Self.volume(1), width: Self.width, motion: MotionSystem(reduceMotion: true))
        defer { bar.close() }
        #expect(await bar.settles(at: Self.width))
        for serial in 1...3 {
            let frames = await bar.show(Self.volume(1, stretch: HUDStretch(direction: .up, serial: serial)), for: 0.3)
            #expect(frames.allSatisfy { abs($0.end - Self.width) < 0.3 })
        }
    }
}

@MainActor @Observable
private final class ShownHUD {
    var hud: HUDState
    /// When SwiftUI got to each press.
    @ObservationIgnored var presses: [TimeInterval] = []
    init(_ hud: HUDState) { self.hud = hud }
}

private struct FedBar: View {
    let shown: ShownHUD
    let width: CGFloat
    let motion: MotionSystem

    var body: some View {
        StretchingLevelBar(hud: shown.hud, width: width, height: 6)
            .onChange(of: shown.hud.stretch) { shown.presses.append(ProcessInfo.processInfo.systemUptime) }
            .frame(width: width + 2 * HostedBar.margin, height: 20)
            .background(Color.black)
            .environment(\.islandMotion, motion)
    }
}

/// One `StretchingLevelBar` in a window off screen.
@MainActor
private final class HostedBar {
    static let margin: CGFloat = 20
    /// Pixels per point of a measurement.
    private static let scale: CGFloat = 4

    /// What one frame draws, in points from the resting bar's left end.
    struct Frame {
        /// The filled part's right end and length; 0 when nothing is filled.
        var end: CGFloat = 0
        var length: CGFloat = 0
        /// The whole bar's length.
        var track: CGFloat = 0
        /// When it was drawn, in seconds.
        var time = ProcessInfo.processInfo.systemUptime
    }

    private let shown: ShownHUD
    private let hosting: NSHostingView<FedBar>
    private let window: NSWindow

    init(_ hud: HUDState, width: CGFloat, motion: MotionSystem = MotionSystem()) {
        _ = NSApplication.shared
        shown = ShownHUD(hud)
        hosting = NSHostingView(rootView: FedBar(shown: shown, width: width, motion: motion))
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: width + 2 * Self.margin, height: 20),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    /// Shows `hud` as the island's header does, with no animation around the change, and returns
    /// the frames drawn in the next `seconds`.
    @discardableResult
    func show(_ hud: HUDState, for seconds: TimeInterval) async -> [Frame] {
        shown.hud = hud
        var frames: [Frame] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            // The last wait is cut short, so a press that follows is not late.
            try? await Task.sleep(for: .seconds(min(0.012, max(0, end.timeIntervalSinceNow))))
            frames.append(frame)
        }
        return frames
    }

    /// For how long the bar has seen a held key at `time`: presses that came before the bar would let go.
    func held(at time: TimeInterval) -> TimeInterval {
        var since = time
        for press in shown.presses.reversed() where press <= time {
            guard since - press < HUDStretch.hold - 0.01 else { break }
            since = press
        }
        return time - since
    }

    /// Whether the fill comes to rest with its right end `end` points along.
    func settles(at end: CGFloat) async -> Bool {
        var still = 0
        return await until(looks: 400, every: .milliseconds(10)) {
            still = abs(frame.end - end) < 0.3 ? still + 1 : 0
            return still == 10
        }
    }

    var frame: Frame {
        let columns = Int(hosting.bounds.width * Self.scale)
        let context = CGContext(data: nil, width: columns, height: 1, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // One row, through the middle of the bar.
        context.translateBy(x: 0, y: -hosting.bounds.midY * Self.scale)
        context.scaleBy(x: Self.scale, y: Self.scale)
        hosting.layer?.render(in: context)
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        let row = (0..<columns).map { pixels[$0 * 4] }
        func span(above threshold: UInt8) -> (start: CGFloat, end: CGFloat)? {
            guard let first = row.firstIndex(where: { $0 > threshold }), let last = row.lastIndex(where: { $0 > threshold })
            else { return nil }
            return (CGFloat(first) / Self.scale - Self.margin, CGFloat(last + 1) / Self.scale - Self.margin)
        }
        var frame = Frame()
        if let fill = span(above: 150) { (frame.end, frame.length) = (fill.end, fill.end - fill.start) }
        if let track = span(above: 20) { frame.track = track.end - track.start }
        return frame
    }
}
