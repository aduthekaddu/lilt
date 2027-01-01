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
        let (_, settled) = try #require(scheduled.last)
        settled.perform()
        #expect(panel.sharingType == .none, "On a busy Mac the fade may only begin now")
        let (again, last) = try #require(scheduled.last)
        #expect(again > island.state.motion.contentFade.exit)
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

    /// A tooltip names a file or a meeting, and the page menu too. Both are windows of AppKit's.
    @Test func whatAppKitOpensForLiltIsHiddenBeforeItShows() {
        func window(_ style: NSWindow.StyleMask) -> NSPanel {
            let panel = NSPanel(contentRect: NSRect(x: -4000, y: -4000, width: 9, height: 9), styleMask: style, backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            return panel
        }
        let windows = PassingWindows(), before = window([.borderless]), settings = window([.titled])
        let island = IslandPanel(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
        defer { windows.mode = .nothing }
        windows.mode = .privateParts
        let after = window([.borderless, .nonactivatingPanel])
        for panel in [before, after, settings, island] { NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: panel) }
        #expect(before.sharingType == .none)
        #expect(after.sharingType == .none)
        #expect(settings.sharingType == .readOnly)
        #expect(island.sharingType == .readOnly, "It has a rule of its own")
        windows.mode = .nothing
        #expect(after.sharingType == .readOnly)
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: after)
        #expect(after.sharingType == .readOnly)
    }

    /// While a stream filmed the island, `sharingType` still read `.none` after the window was back in the picture.
    /// A request that came then stayed visible.
    @Test func aWindowThatMisreportsItselfIsHiddenAllTheSame() {
        final class Filmed: NSPanel {
            var asked: [NSWindow.SharingType] = []
            override var sharingType: NSWindow.SharingType { get { .none } set { asked.append(newValue) } }
        }
        let panel = Filmed(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        panel.asked = []
        panel.hideFromCapture(false)
        panel.hideFromCapture(true)
        #expect(panel.asked == [.readOnly, .none])
    }
}
