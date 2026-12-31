import AppKit
import LiltCore
import Testing
@testable import Lilt

private let t0 = Date(timeIntervalSinceReferenceDate: 840_000_000)

@MainActor
@Suite("Vertical pull, dual bubbles, Duo view, and ambient hairline")
struct VerticalPullAndDuoViewTests {
    private static let music = Activity(
        id: "music", source: "nowplaying", priority: .active,
        content: .nowPlaying(NowPlayingContent(title: "Drift", artist: "Artist", isPlaying: false, duration: 240, elapsed: 120, elapsedAnchor: t0)),
        startedAt: t0
    )

    private static let timer = Activity(
        id: "tea", source: "timer", priority: .active,
        content: .timer(TimerContent(label: "Tea", duration: 300, phase: .paused(remaining: 150))),
        startedAt: t0.addingTimeInterval(5)
    )

    private static let build = Activity(
        id: "build", source: "external:cli", priority: .active,
        content: .generic(GenericContent(title: "Build", subtitle: "Compiling", symbol: "hammer.fill", progress: 0.6,
                                         accent: ActivityColor(red: 0.25, green: 0.55, blue: 1.0))),
        startedAt: t0.addingTimeInterval(10)
    )

    @Test(arguments: [true, false])
    func pullingDownOpensAndPushingUpClosesWithLiveHeightTracking(naturalScrolling: Bool) async throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.watchClicks = { _ in nil }
        rig.host.pressedButtons = { 0 }
        rig.controller.send(.upsert(Self.music, alert: false))

        let closedHeight = rig.controller.state.geometry.height
        var trackpad = Trackpad(naturalScrolling: naturalScrolling)
        let downStep: Int32 = naturalScrolling ? 14 : -14
        let downEvents = try trackpad.gesture(x: 0, y: downStep, steps: 8)
        for event in downEvents.dropLast() { rig.host.scrolled(event) }

        #expect(rig.controller.model.verticalPull.isSliding)
        #expect(rig.controller.state.verticalPull != nil)
        #expect(rig.controller.state.geometry.height > closedHeight + 20)
        #expect(!rig.controller.model.isExpanded)

        rig.host.scrolled(try #require(downEvents.last))
        #expect(rig.controller.model.isExpanded)
        #expect(await until { rig.controller.model.verticalPull == .idle && rig.controller.pendingWork == 0 })
        #expect(rig.controller.state.verticalPull == nil)

        // Push back up to close.
        let openHeight = rig.controller.state.geometry.height
        let upStep: Int32 = naturalScrolling ? -14 : 14
        let upEvents = try trackpad.gesture(x: 0, y: upStep, steps: 8)
        for event in upEvents.dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.state.geometry.height < openHeight - 20)
        rig.host.scrolled(try #require(upEvents.last))
        #expect(!rig.controller.model.isExpanded)
        #expect(await until { rig.controller.model.verticalPull == .idle && rig.controller.pendingWork == 0 })
    }

    @Test func reduceMotionSkipsContinuousPullFramesWhileStillOpening() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.watchClicks = { _ in nil }
        rig.host.pressedButtons = { 0 }
        rig.controller.updateMotion(MotionSystem(reduceMotion: true))
        rig.controller.send(.upsert(Self.music, alert: false))

        var trackpad = Trackpad(naturalScrolling: true)
        let events = try trackpad.gesture(x: 0, y: 14, steps: 8)
        for event in events.dropLast() { rig.host.scrolled(event) }
        #expect(rig.controller.state.verticalPull == nil)
        rig.host.scrolled(try #require(events.last))
        #expect(rig.controller.model.isExpanded)
    }

    @Test func leftBubbleCanBeHoveredAndClickedThroughHostView() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.watchClicks = { _ in nil }
        rig.controller.send(.upsert(Self.music, alert: false))
        rig.controller.send(.upsert(Self.timer, alert: false))
        rig.controller.send(.upsert(Self.build, alert: false))

        let geometry = rig.controller.layout.restingGeometry(for: rig.controller.model)
        let left = try #require(geometry.leftBubble)
        let center = NSPoint(x: rig.host.bounds.midX + left.x, y: rig.host.bounds.maxY - left.y)
        let gap = NSPoint(x: rig.host.bounds.midX + left.x + left.diameter / 2 + BubbleGeometry.gap / 2,
                          y: rig.host.bounds.maxY - left.y)

        #expect(rig.host.hitTest(rig.host.convert(gap, to: rig.host.superview)) == nil)
        #expect(rig.host.hitTest(rig.host.convert(center, to: rig.host.superview)) === rig.host)

        let windowPoint = rig.host.convert(center, to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint, modifierFlags: [],
                                                   timestamp: 1, windowNumber: rig.window.panel.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        rig.host.mouseDown(with: down)
        #expect(rig.controller.model.expansion == .expanded(page: .activity(Self.music.id), origin: .click))
    }

    @Test func duoViewRendersAtAllThreeSizesWithoutLeakingPendingWork() async throws {
        let island = DrawnIsland(MotionSystem())
        defer { island.close() }
        island.controller.send(.upsert(Self.music, alert: false))
        island.controller.send(.upsert(Self.timer, alert: false))
        island.controller.send(.command(.expand))
        island.controller.send(.toggleDuo)
        #expect(island.controller.model.isDuo)

        for size in OpenSize.allCases {
            island.controller.updateOpenSize(size)
            try await island.settle()
            let picture = try island.picture()
            #expect(picture.pixels.count > 0)
            #expect(island.controller.pendingWork == 0)
        }
    }

    @Test func ambientProgressHairlineDrawsOnlyWhenEnabledAndStaysZeroHzWhenPaused() async throws {
        let island = DrawnIsland(MotionSystem())
        defer { island.close() }
        island.controller.updateAppearance(surface: .black, accent: ActivityColor(red: 0.2, green: 0.85, blue: 0.4),
                                           ambientGlow: false, ambientProgress: true)
        island.controller.send(.upsert(Self.build, alert: false))
        try await island.settle()
        let withHairline = try island.picture().pixels

        island.controller.updateAppearance(surface: .black, accent: ActivityColor(red: 0.2, green: 0.85, blue: 0.4),
                                           ambientGlow: false, ambientProgress: false)
        try await island.settle()
        let withoutHairline = try island.picture().pixels

        #expect(withHairline != withoutHairline)
        #expect(island.controller.pendingWork == 0)
    }

    @Test func newPreferencesPersistAndPropagateToBehavior() {
        let defaults = MemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.ambientProgress)
        #expect(prefs.dualBubbles)
        #expect(!prefs.autoDuo)
        #expect(prefs.behavior.dualBubbles)
        #expect(!prefs.behavior.autoDuo)

        prefs.ambientProgress = false
        prefs.dualBubbles = false
        prefs.autoDuo = true

        let reloaded = Preferences(defaults: defaults)
        #expect(!reloaded.ambientProgress)
        #expect(!reloaded.dualBubbles)
        #expect(reloaded.autoDuo)
        #expect(!reloaded.behavior.dualBubbles)
        #expect(reloaded.behavior.autoDuo)
    }
}
