import AppKit
import LiltCore
import Testing
@testable import Lilt

private let t0 = Date(timeIntervalSinceReferenceDate: 840_000_000)

@MainActor
@Suite("Dual bubbles and Duo view")
struct DuoViewTests {
    static let music = Activity(
        id: "music", source: "nowplaying", priority: .active,
        content: .nowPlaying(NowPlayingContent(title: "Drift", artist: "Artist", isPlaying: false, duration: 240, elapsed: 120, elapsedAnchor: t0)),
        startedAt: t0
    )

    static let timer = Activity(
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

    /// The page behind the split button is so much narrower that it does not reach the pointer that pressed it.
    @Test func leavingDuoGivesThePointerTimeToCome() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.watchClicks = { _ in nil }
        rig.controller.send(.upsert(Self.music, alert: false))
        rig.controller.send(.upsert(Self.timer, alert: false))
        rig.controller.send(.command(.expand))
        rig.controller.send(.toggleDuo)
        rig.cross(to: NSPoint(x: rig.host.islandRect.maxX - 30, y: rig.host.islandRect.maxY - 16))
        try #require(rig.controller.model.pointer == .inside)

        var waits: [TimeInterval] = []
        rig.controller.after = { seconds, _ in waits.append(seconds) }
        rig.controller.send(.toggleDuo)
        #expect(rig.controller.model.pointer == .outside && rig.controller.model.timers[.collapse] != nil)
        #expect(waits == [rig.controller.model.behavior.peekDuration])

        // A pointer that really leaves closes the island as soon as ever.
        rig.cross(to: NSPoint(x: rig.host.islandRect.midX, y: rig.host.islandRect.midY))
        waits = []
        rig.cross(to: NSPoint(x: rig.host.islandRect.midX, y: rig.host.islandRect.minY - 40))
        #expect(waits == [rig.controller.model.behavior.collapseDelay])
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

    /// Half a page cuts what an agent asks, so it leads to the page and holds no Allow.
    @Test func anAgentThatAsksIsAnsweredOnItsPage() async throws {
        let key = AgentSessionKey(agent: .claude, id: "s")
        var session = AgentSession(key: key, project: "site", startedAt: t0)
        session.requests = [AgentRequest(id: "r", subject: .plan("Go"))]
        let island = PointedIsland()
        defer { island.close() }
        island.controller.send(.upsert(Self.music, alert: false))
        island.controller.send(.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                                content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: t0), alert: false))
        island.controller.send(.command(.expand))
        island.controller.send(.toggleDuo)
        await island.pointer.settle(0.1)
        let spoken = await island.pointer.spoken()
        #expect(!spoken.contains { ["Start", "Keep planning", "Allow", "Deny"].contains($0.words) })
        try #require(spoken.first { $0.words == "Open to answer" }).press()
        #expect(island.controller.model.expansion.page == .activity(AgentLedger.activityID))
    }

    @Test func newPreferencesPersistAndPropagateToBehavior() {
        let defaults = MemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.dualBubbles)
        #expect(!prefs.autoDuo)
        #expect(prefs.behavior.dualBubbles)
        #expect(!prefs.behavior.autoDuo)

        prefs.dualBubbles = false
        prefs.autoDuo = true

        let reloaded = Preferences(defaults: defaults)
        #expect(!reloaded.dualBubbles)
        #expect(reloaded.autoDuo)
        #expect(!reloaded.behavior.dualBubbles)
        #expect(reloaded.behavior.autoDuo)
    }
}

extension PointerTests {
    @MainActor
    @Suite("Titles side by side")
    struct DuoTitleTests {
        /// The wash behind a title goes a little past the words. What looks like the button is the button.
        @Test func aTitleIsClickedAtTheEdgeOfItsWash() async {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.send(.upsert(DuoViewTests.music, alert: false))
            island.controller.send(.upsert(DuoViewTests.timer, alert: false))
            island.controller.send(.command(.expand))
            island.controller.send(.toggleDuo)
            await island.pointer.settle(0.1)
            #expect(island.controller.model.isDuo)
            // Beside the button the click would close the island.
            await island.pointer.click(island.body(fromRight: -4, fromTop: 10))
            #expect(island.controller.model.expansion.page == .activity(DuoViewTests.music.id))
            #expect(!island.controller.model.isDuo)
        }
    }
}
