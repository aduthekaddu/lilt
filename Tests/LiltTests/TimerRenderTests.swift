import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// A running timer's ring and time, drawn by Lilt's views in a window that is never ordered
/// front. Animations run there, so what a person would see is read from the pixels. Other suites
/// share the main thread and can hold it for seconds, so a look that came too late is taken again,
/// for up to `patience` looks at each of `rounds` movements.
@MainActor
@Suite("Running timer on screen", .serialized)
struct TimerRenderTests {
    fileprivate static let patience = 300
    private static let rounds = 10

    /// Each second the arc of a long timer moves by less than a pixel. Sliding it there kept the
    /// screen redrawing at the display's rate for most of every second.
    @Test func aTickMovesTheRingAtOnce() async {
        let shown = OffscreenTimer(.ring, duration: 8)
        defer { shown.close() }
        let ticks = await shown.watch(for: 2.6) { $0.count >= 2 }
        #expect(ticks.count >= 2, "The ring did not move: \(ticks)")
        #expect(ticks.count <= 4, "The ring slid between ticks: \(ticks)")
    }

    @Test func addedTimeSlidesTheRing() async throws {
        let shown = OffscreenTimer(.ring, duration: 60, elapsed: 30)
        defer { shown.close() }
        var slid = false
        var slides: [[Int]] = []
        for _ in 1...Self.rounds where !slid {
            let before = try #require(await shown.watch(for: 0.1).last)
            shown.extend(by: 60)
            let slide = await shown.watch(for: 0.8) { $0.last! < before }
            let after = try #require(slide.last)
            try #require(after < before)
            slid = slide.contains { $0 < before && $0 > after }
            slides.append([before] + slide)
        }
        #expect(slid, "The ring jumped: \(slides)")
    }

    @Test func withReduceMotionAddedTimeSetsTheRingAtOnce() async throws {
        let shown = OffscreenTimer(.ring, duration: 60, elapsed: 30, motion: MotionSystem(reduceMotion: true))
        defer { shown.close() }
        let before = try #require(await shown.watch(for: 0.1).last)
        shown.extend(by: 60)
        let steps = await shown.watch(for: 0.8) { $0.last! < before }
        #expect(try #require(steps.last) < before)
        #expect(steps.count <= 3, "The ring slid from \(before): \(steps)")
    }

    /// Between the wings and the open island the time grows while its orange gives way to white.
    @Test func theTimeCrossFadesAsTheIslandOpensAndCloses() async throws {
        let shown = OffscreenTimer(.remaining, duration: 300)
        defer { shown.close() }
        _ = await shown.watch(for: 0.1)
        #expect(shown.ink.orange > shown.ink.white)
        var crossed: Set<MorphStage> = []
        for _ in 1...Self.rounds where crossed.count < 2 {
            for stage in [MorphStage.expanded, .compact] {
                withAnimation(.linear(duration: 0.5)) { shown.model.stage = stage }
                // The wings' small orange time has little white in it; the open island's has no orange.
                let end = Date().addingTimeInterval(0.8)
                while Date() < end {
                    try await Task.sleep(for: .milliseconds(30))
                    let ink = shown.ink
                    if ink.orange > 15 * ink.pixelsPerPoint, ink.white > 75 * ink.pixelsPerPoint { crossed.insert(stage) }
                }
            }
        }
        #expect(crossed == [.expanded, .compact], "The colours crossed only on the way to \(crossed).")
        await until(looks: Self.patience, every: .milliseconds(30)) { shown.ink.orange > shown.ink.white }
        #expect(shown.ink.orange > shown.ink.white)
    }

    /// The time is centred on its slot, so the slot loses a digit when the time does.
    @Test func theSlotNarrowsWithTheCountdown() async {
        let shown = OffscreenTimer(.remaining, duration: 600, slot: true)
        defer { shown.close() }
        #expect(abs(shown.width - Self.width(of: "10:00")) < 1)
        let narrower = Self.width(of: "9:59")
        await until(looks: Self.patience, every: .milliseconds(30)) { abs(shown.width - narrower) < 1 }
        #expect(abs(shown.width - narrower) < 1)
    }

    @Test(arguments: [(TimeInterval(5), "0:05"), (90, "1:30"), (900, "15:00"), (5400, "1:30:00"), (43_200, "12:00:00")])
    func theSlotIsAsWideAsTheTime(remaining: TimeInterval, text: String) {
        let shown = OffscreenTimer(.remaining, duration: remaining, slot: true)
        defer { shown.close() }
        #expect(abs(shown.width - Self.width(of: text)) < 1)
    }

    private static func width(of text: String) -> CGFloat {
        NSHostingView(rootView: Text(text).font(MorphMetrics.timerFont(.compact)).fixedSize()).fittingSize.width
    }
}

@MainActor
private final class OffscreenTimer {
    @MainActor @Observable final class Model {
        var timer: TimerContent
        var stage = MorphStage.compact
        init(_ timer: TimerContent) { self.timer = timer }
    }

    struct Content: View {
        let model: Model
        let role: MorphRole
        let motion: MotionSystem
        let slot: Bool
        @Namespace private var namespace

        var body: some View {
            let activity = Activity(id: "timer.1", source: "timer", priority: .active, content: .timer(model.timer),
                                    startedAt: Date(timeIntervalSinceReferenceDate: 0))
            if slot {
                SharedSlot(activity: activity, role: role, stage: model.stage).environment(\.morphNamespace, namespace)
            } else {
                SharedElement(activity: activity, role: role, stage: model.stage)
                    .environment(\.islandMotion, motion)
                    .frame(width: 160, height: 60)
                    .background(Color.black)
            }
        }
    }

    let model: Model
    private let window: NSWindow
    private let hosting: NSHostingView<Content>

    init(_ role: MorphRole, duration: TimeInterval, elapsed: TimeInterval = 0, motion: MotionSystem = MotionSystem(), slot: Bool = false) {
        _ = NSApplication.shared
        model = Model(TimerContent(label: "Tea", duration: duration, endsAt: Date().addingTimeInterval(duration - elapsed)))
        hosting = NSHostingView(rootView: Content(model: model, role: role, motion: motion, slot: slot))
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 160, height: 60),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func extend(by seconds: TimeInterval) {
        var timer = model.timer
        guard case .running(let endsAt) = timer.phase else { return }
        timer.duration += seconds
        timer.phase = .running(endsAt: endsAt + seconds)
        model.timer = timer
    }

    var width: CGFloat { hosting.fittingSize.width }

    /// Area covered by each colour in pixels and the number of pixels per square point.
    var ink: (orange: Double, white: Double, pixelsPerPoint: Double) {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return (0, 0, 1) }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        // Read straight from memory: other tests share the main thread and wait on the clock.
        let pixels = UnsafeRawBufferPointer(start: rep.bitmapData, count: rep.bytesPerRow * rep.pixelsHigh)
        var orange = 0, white = 0
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[pixel]), green = Int(pixels[pixel + 1]), blue = Int(pixels[pixel + 2])
            orange += max(0, red - blue)
            white += min(red, green, blue)
        }
        let pixelsPerPoint = Double(rep.pixelsWide * rep.pixelsHigh) / (hosting.bounds.width * hosting.bounds.height)
        return (Double(orange) / 255, Double(white) / 255, pixelsPerPoint)
    }

    /// The amounts of orange drawn over `seconds`, without repeats: one for each place the arc was
    /// seen. It goes on, within the suite's patience, until they are `enough`.
    func watch(for seconds: TimeInterval, until enough: ([Int]) -> Bool = { _ in true }) async -> [Int] {
        var seen: [Int] = [], looks = 0
        let start = Date()
        repeat {
            looks += 1
            try? await Task.sleep(for: .milliseconds(30))
            let orange = Int(ink.orange.rounded())
            if seen.last != orange { seen.append(orange) }
        } while Date() < start + seconds || (!enough(seen) && looks < TimerRenderTests.patience)
        return seen
    }
}
