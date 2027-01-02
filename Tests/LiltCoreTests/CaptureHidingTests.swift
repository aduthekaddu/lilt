import Foundation
import LiltletKit
import Testing
@testable import LiltCore

@Suite("What a capture can see")
struct CaptureHidingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func activity(_ source: String, _ content: ActivityContent = .generic(GenericContent(title: "News", symbol: "bell")),
                          priority: ActivityPriority = .active) -> Activity {
        Activity(id: ActivityID(source), source: source, priority: priority, content: content, startedAt: now)
    }

    @Test func privateActivities() throws {
        let key = AgentSessionKey(agent: .codex, id: "1")
        let session = AgentSession(key: key, project: "App", startedAt: now)
        let board = AgentBoard(sessions: [session], focus: key)
        let question = try QuestionRequest(title: "Ship?", buttons: ["Yes"], process: 1).activity(for: "request", now: now)
        let event = CalendarEventFacts(id: "1", title: "Call", start: now + 60)
        let calendar = try #require(UpcomingEvents.activity(for: event, phase: .upcoming, now: now))
        var command = activity("line")
        command.id = "line.run.1"
        // It can repeat a note, a snippet's name or a clip.
        let receipt = activity("line")
        for item in [activity("agents", .agents(board)), activity("clipboard", .clipboard(ClipboardContent())),
                     activity("shelf", .shelf(ShelfContent(items: []))), question, calendar, command, receipt,
                     activity("external:cli"), activity("external:build"), activity("a source of tomorrow"),
                     activity("transform", .files(FileWork(number: 1, kind: .copyText, files: ["a"]))),
                     activity("liltlet", .liltlet(LiltletPage(manifest: LiltletManifest(id: "tea", name: "Tea", detail: "Counts cups", run: ["tea"]))))] {
            #expect(item.isPrivate, "\(item.source)")
        }
    }

    @Test func publicActivities() {
        for source in ["heat", "drives", "audio", "keepawake", "welcome", "notice", "shelf.full"] {
            #expect(!activity(source).isPrivate, "\(source)")
        }
        #expect(!activity("nowplaying", .nowPlaying(.init(title: "Song", artist: "Band", isPlaying: true, elapsedAnchor: now))).isPrivate)
        #expect(!activity("timer", .timer(.init(label: "Tea", duration: 60, endsAt: now + 60))).isPrivate)
        #expect(!activity("battery", .battery(.init(level: 1, isCharging: false, isPluggedIn: true, event: .full))).isPrivate)
        #expect(!activity("vitals", .vitals).isPrivate)
    }

    @Test func wingsBothBubblesAndAPeek() {
        var model = IslandModel()
        let script = activity("external:cli", priority: .ambient)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(script, alert: false), now: now)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(activity("notice"), alert: false), now: now)
        #expect(model.presentation.bubble == script)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(activity("welcome", priority: .urgent), alert: true), now: now)
        #expect(model.presentation.kind == .peek)
        #expect(model.presentation.leftBubble == script)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.setBehavior(IslandBehavior(dualBubbles: false)), now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.suppress(.userHidden, true), now: now)
        #expect(!model.showsPrivateContent(at: now))
    }

    @Test func homeHeaderAndLine() {
        var model = IslandModel()
        _ = model.reduce(.command(.expand), now: now)
        _ = model.reduce(.upsert(activity("clipboard", .clipboard(.init())), alert: false), now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.agenda([CalendarEventFacts(id: "a", title: "Call", start: now + 600)]), now: now)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.agenda([]), now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(activity("external:ci"), alert: true), now: now)
        #expect(model.expansion.page == .home)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.hud(.init(kind: .volume, level: 0.5)), now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.openLine, now: now)
        #expect(model.showsPrivateContent(at: now))
    }

    /// Home names a meeting until the minute it starts in.
    @Test func homeIsPrivateUntilItsLastMeetingHasStarted() {
        var model = IslandModel()
        _ = model.reduce(.command(.expand), now: now)
        let start = now + 600
        _ = model.reduce(.agenda([CalendarEventFacts(id: "a", title: "Call", start: start)]), now: now)
        #expect(model.showsPrivateContent(at: start - 1))
        #expect(!model.showsPrivateContent(at: start))
        _ = model.reduce(.agenda([CalendarEventFacts(id: "a", title: "Call", start: start + 30)]), now: now)
        #expect(model.showsPrivateContent(at: start + 45))
        #expect(!model.showsPrivateContent(at: start + 60))
    }

    @Test(arguments: [true, false])
    func eitherHalfOfDuo(_ first: Bool) {
        var model = IslandModel()
        let script = activity("external:cli", priority: first ? .urgent : .ambient)
        _ = model.reduce(.upsert(activity("notice"), alert: false), now: now)
        _ = model.reduce(.upsert(script, alert: false), now: now)
        _ = model.reduce(.command(.expand), now: now)
        _ = model.reduce(.toggleDuo, now: now)
        #expect(model.expansion.page == (first ? .duo(script.id, "notice") : .duo("notice", script.id)))
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.selectPage(.activity("notice")), now: now)
        #expect(!model.showsPrivateContent(at: now))
    }

    @Test func theShelfIsPrivateEvenWhileSlidingIntoView() {
        var model = IslandModel()
        _ = model.reduce(.dragEntered, now: now)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(activity("shelf", .shelf(.init(items: [.init(path: "/a", name: "a", isDirectory: false)]))), alert: false), now: now)
        _ = model.reduce(.dropped, now: now)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.selectPage(.home), now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.pageSwipe(.began(drawn: 0, distance: 430, at: 0)), now: now)
        _ = model.reduce(.pageSwipe(.moved(x: -80, y: 0, at: 0.1)), now: now)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.command(.collapse), now: now)
        #expect(!model.showsPrivateContent(at: now))
    }

    @Test func theClosedShelfIsANumberAndItsPeekAName() {
        var model = IslandModel()
        let shelf = activity("shelf", .shelf(.init(items: [.init(path: "/a", name: "a", isDirectory: false)])))
        _ = model.reduce(.upsert(shelf, alert: false), now: now)
        #expect(model.presentation.kind == .compact)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.upsert(shelf, alert: true), now: now)
        #expect(model.presentation.kind == .peek)
        #expect(model.showsPrivateContent(at: now))
        _ = model.reduce(.dismissPeek, now: now)
        #expect(!model.showsPrivateContent(at: now))
        _ = model.reduce(.command(.expand), now: now)
        #expect(model.showsPrivateContent(at: now))
    }

    @Test func onlyTheLastUninterruptedFadeLetsTheIslandBack() throws {
        var curtain = CaptureCurtain()
        #expect(!curtain.isHidden)
        _ = curtain.update(.privateParts, isPrivate: true)
        #expect(curtain.isHidden)
        let oldWait = curtain.update(.privateParts, isPrivate: false)
        let old = try #require(oldWait)
        #expect(curtain.isHidden)
        _ = curtain.update(.privateParts, isPrivate: true)
        curtain.settled(old)
        #expect(curtain.isHidden)
        let currentWait = curtain.update(.privateParts, isPrivate: false)
        let current = try #require(currentWait)
        _ = curtain.update(.privateParts, isPrivate: false)
        curtain.settled(old)
        #expect(curtain.isHidden)
        curtain.settled(current)
        #expect(!curtain.isHidden)
    }

    @Test func changingTheSettingWithARequestOpen() {
        var curtain = CaptureCurtain()
        _ = curtain.update(.nothing, isPrivate: true)
        #expect(!curtain.isHidden)
        _ = curtain.update(.privateParts, isPrivate: true)
        #expect(curtain.isHidden)
        _ = curtain.update(.nothing, isPrivate: true)
        #expect(!curtain.isHidden)
        for showing in [true, false] {
            _ = curtain.update(.everything, isPrivate: showing)
            #expect(curtain.isHidden)
        }
    }
}
