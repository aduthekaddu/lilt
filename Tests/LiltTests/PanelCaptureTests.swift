import AppKit
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Windows in pictures and calls", .serialized)
struct PanelCaptureTests {
    private func controller(_ mode: CaptureHiding) -> IslandController {
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false, captureHiding: mode), motion: MotionSystem())
        controller.watchClicks = { _ in nil }
        return controller
    }

    @Test func aRequestIsHiddenBeforeItsFirstRenderAndThroughItsLastFade() async throws {
        let island = controller(.privateParts)
        let window = IslandWindow(controller: island, actions: IslandActions(), artwork: ArtworkProvider())
        let panel = window.panel
        let renderer = EagerRenderer { (island.state.presentation, panel.sharingType) }
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        island.after = { scheduled.append(($0, $1)) }
        let request = try QuestionRequest(title: "Allow?", buttons: ["Yes"], process: 1).activity(for: "one", now: Date())
        #expect(panel.sharingType == .readOnly)
        island.send(.upsert(request, alert: true))
        #expect(renderer.shown.0 == .peek(request))
        #expect(renderer.shown.1 == .none)
        island.send(.end(request.id))
        #expect(renderer.shown.0 == .dormant)
        #expect(panel.sharingType == .none)
        let (delay, old) = try #require(scheduled.last)
        #expect(delay >= island.state.motion.contentFade.exit)

        island.send(.upsert(request, alert: true))
        #expect(old.isCancelled)
        island.send(.end(request.id))
        old.perform()
        #expect(panel.sharingType == .none)
        let (_, last) = try #require(scheduled.last)
        last.perform()
        if island.isShapeMoving { #expect(panel.sharingType == .none) }
        await until { panel.sharingType == .readOnly }
        #expect(panel.sharingType == .readOnly)
    }

    @Test func anEventArrivingOnHomeIsHiddenBeforeItsTitleAppears() {
        let island = controller(.privateParts)
        let window = IslandWindow(controller: island, actions: IslandActions(), artwork: ArtworkProvider())
        island.send(.command(.expand))
        let renderer = EagerRenderer { (island.state.agenda.first?.title, window.panel.sharingType) }
        #expect(renderer.shown.1 == .readOnly)
        island.send(.agenda([CalendarEventFacts(id: "call", title: "Review", start: Date() + 1200)]))
        #expect(renderer.shown.0 == "Review")
        #expect(renderer.shown.1 == .none)
    }

    @Test func theCommandChangesTheSettingOnThisMac() throws {
        let defaults = MemoryDefaults()
        defaults.set("unknown", forKey: Preferences.Key.captureHiding.rawValue)
        let preferences = Preferences(defaults: defaults, macReducesMotion: false)
        #expect(preferences.captureHiding == .nothing)
        let island = controller(.nothing)
        let window = IslandWindow(controller: island, actions: IslandActions(), artwork: ArtworkProvider())
        preferences.onChange = { [weak preferences] in
            if let preferences { island.send(.setBehavior(preferences.behavior)) }
        }
        let commands = CommandReceiver(controller: island, timers: TimerSource(defaults: defaults))
        commands.setCaptureHiding = { preferences.captureHiding = $0 }
        let request = try QuestionRequest(title: "Allow?", buttons: ["Yes"], process: 1).activity(for: "one", now: Date())
        island.send(.upsert(request, alert: true))
        #expect(window.panel.sharingType == .readOnly)
        #expect(commands.handle("capture-hide:private") == .accepted())
        #expect(window.panel.sharingType == .none)
        #expect(Preferences(defaults: defaults, macReducesMotion: false).captureHiding == .privateParts)
        #expect(preferences.backup(app: "").settings["captureHiding"] == nil)
        preferences.restore(SettingsBackup(app: "", settings: ["captureHiding": .text("nothing")]))
        for bad in ["capture-hide", "capture-hide:bad", "capture-hide::off", "capture-hide:off:extra"] {
            guard case .refused = commands.handle(bad) else { Issue.record("Accepted \(bad)"); continue }
        }
        #expect(preferences.captureHiding == .privateParts)
        #expect(commands.handle("capture-hide:off") == .accepted())
        #expect(window.panel.sharingType == .readOnly)
        island.send(.end(request.id))
        #expect(commands.handle("capture-hide:on") == .accepted())
        #expect(window.panel.sharingType == .none)
    }

    @Test func aPieceAndItsNeckFollowTheirOwnActivity() throws {
        let rig = PieceControllerTests.Rig()
        defer { rig.close() }
        rig.island.send(.setBehavior(IslandBehavior(haptics: false, captureHiding: .privateParts)))
        rig.music()
        rig.pieces.float("nowplaying")
        rig.settle()
        let music = try #require(rig.pieces.pieces.first)
        rig.ask("swift build")
        rig.press(AgentLedger.activityID)
        rig.drag(to: 40, 60)
        let agent = try #require(rig.pieces.pieces.first { $0.id == AgentLedger.activityID })
        let neck = try #require(agent.neckPanel)
        #expect(music.panel.sharingType == .readOnly)
        #expect(agent.panel.sharingType == .none)
        #expect(neck.sharingType == .none)
        rig.island.send(.setBehavior(IslandBehavior(haptics: false, captureHiding: .everything)))
        #expect(music.panel.sharingType == .none)
        rig.island.send(.setBehavior(IslandBehavior(haptics: false)))
        #expect(agent.panel.sharingType == .readOnly)
        #expect(neck.sharingType == .readOnly)
        rig.letGo()
        rig.settle()
    }
}
