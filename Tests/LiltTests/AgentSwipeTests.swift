import AppKit
@testable import LiltCore
import Testing
@testable import Lilt

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let lilt = AgentSessionKey(agent: .claude, id: "1"), web = AgentSessionKey(agent: .codex, id: "2"), docs = AgentSessionKey(agent: .opencode, id: "3")

/// Agents that have all finished, so nothing on their page moves by itself.
private func agents(_ keys: [AgentSessionKey] = [lilt, web, docs], asking: AgentSessionKey? = nil, subject: AgentRequest.Subject = .plan("Go")) -> Activity {
    let sessions = keys.map { key in
        var session = AgentSession(key: key, project: ["1": "lilt", "2": "website", "3": "beyond"][key.id]!, startedAt: start)
        session.headline = ["1": "Let two fingers go from agent to agent", "2": "Make the page load faster", "3": "Write the first lesson"][key.id]!
        session.state = .finished
        session.turnEndedAt = start.addingTimeInterval(40)
        session.stage = ["1": AgentStage.command(AgentCommand("swift test")), "2": .command(AgentCommand("npm run build\nnpm test")), "3": .command(AgentCommand("git status"))][key.id]!
        if key == asking { session.requests = [AgentRequest(id: "r", subject: subject)] }
        return session
    }
    return Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .active,
                    content: .agents(AgentBoard(sessions: sessions, focus: asking ?? keys[0])), startedAt: start)
}

@MainActor
@Suite("Two fingers over the agents")
struct AgentSwipeInputTests {
    /// Points on the page, from the island's middle and its top.
    private static let card = CGPoint(x: -60, y: 150), faces = CGPoint(x: 215, y: 120), name = CGPoint(x: -60, y: 60)

    private func open(_ agents: Activity) throws -> PointerRig {
        let rig = try PointerRig()
        rig.controller.watchClicks = { _ in nil }
        rig.host.pressedButtons = { 0 }
        rig.controller.send(.upsert(SwipedIsland.activities[2], alert: false))
        rig.controller.send(.upsert(agents, alert: false))
        rig.controller.send(.command(.expand))
        rig.controller.send(.selectPage(.activity(agents.id)))
        return rig
    }

    private func place(_ point: CGPoint, in host: IslandHostView) -> NSPoint {
        host.convert(NSPoint(x: host.bounds.midX + point.x, y: host.bounds.maxY - point.y), to: nil)
    }

    private func agent(_ rig: PointerRig) -> AgentSessionKey? { rig.controller.model.presentation.agentInView }

    /// macOS turns the distances round for people who scroll the other way. The card goes where any other content would.
    @Test(arguments: [true, false], [card, faces])
    func upAndDownGoToTheNextAgentAndNeverCloseTheIsland(naturalScrolling: Bool, point: CGPoint) async throws {
        let rig = try open(agents())
        defer { rig.close() }
        let at = place(point, in: rig.host), up: Int32 = -14
        var trackpad = Trackpad(naturalScrolling: naturalScrolling)
        for (y, agent) in [(up, web), (up, docs), (up, docs), (-up, web), (-up, lilt), (-up, lilt)] {
            for event in try trackpad.gesture(x: 0, y: y, steps: 10, momentum: 20) {
                // The faces are in a list of their own, which would scroll along.
                #expect(rig.host.scrolled(event, at: at))
            }
            #expect(self.agent(rig) == agent)
            #expect(rig.controller.model.isExpanded)
        }
        #expect(await until { rig.controller.model.agentSwipe == .idle && rig.controller.pendingWork == 0 })
        #expect(rig.controller.state.agentSlide == nil)
        // A mouse wheel over the faces is their list's.
        #expect(!rig.host.scrolled(try trackpad.wheel(x: 0), at: at))
    }

    @Test func overTheNameTheyCloseTheIsland() throws {
        let rig = try open(agents())
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: -14, steps: 10) { #expect(!rig.host.scrolled(event, at: place(Self.name, in: rig.host))) }
        #expect(!rig.controller.model.isExpanded)
    }

    @Test func withOneAgentTheyCloseTheIsland() throws {
        let rig = try open(agents([lilt]))
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: -14, steps: 10) { rig.host.scrolled(event, at: place(Self.card, in: rig.host)) }
        #expect(!rig.controller.model.isExpanded)
    }

    @Test func sidewaysTheyStillChangeThePage() throws {
        let rig = try open(agents())
        defer { rig.close() }
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: -20, y: 1, steps: 12) { rig.host.scrolled(event, at: place(Self.card, in: rig.host)) }
        #expect(rig.controller.model.expansion.page == .activity("build"))
        #expect(rig.controller.model.agentSwipe == .idle)
    }

    @Test func aButtonHeldDownKeepsTheAgent() throws {
        let rig = try open(agents())
        defer { rig.close() }
        rig.host.pressedButtons = { 1 }
        var trackpad = Trackpad(naturalScrolling: true)
        for event in try trackpad.gesture(x: 0, y: -14, steps: 10) { rig.host.scrolled(event, at: place(Self.card, in: rig.host)) }
        #expect(agent(rig) == lilt && rig.controller.model.isExpanded)
    }
}

extension PointerTests {
    @MainActor
    @Suite("Faces of the agents", .serialized)
    struct AgentFaceTests {
        private func open(_ agents: Activity) async throws -> (PointedIsland, IslandHostView) {
            let island = PointedIsland()
            island.controller.send(.upsert(agents, alert: false))
            await island.open()
            island.controller.send(.selectPage(.activity(agents.id)))
            island.controller.send(.pointerEntered)
            await island.pointer.settle(0.4)
            return (island, try #require(island.pointer.panel.contentView as? IslandHostView))
        }

        /// The one that waits is in front, and stays there on the closed island. The user may still look at another.
        @Test func aClickBringsAnAgentInViewWhileAnotherWaits() async throws {
            let (island, _) = try await open(agents(asking: web))
            defer { island.close() }
            let face = try #require(await island.pointer.spoken().first { $0.words.hasPrefix("OpenCode on beyond") })
            let area = island.pointer.area(of: face)
            await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            #expect(island.controller.model.presentation.agentInView == docs)
            #expect(island.controller.state.agentSlide != nil, "the card glides in")
            await island.until { island.controller.model.agentSwipe == .idle }
            await island.pointer.settle(0.3)
            let words = await island.pointer.spoken().map(\.words)
            #expect(words.contains { $0.contains("Write the first lesson") } && !words.contains { $0 == "Allow" }, "\(words)")
        }

        /// Fingers on a long request read it. On the faces beside it they go to the next agent.
        @Test func aLongRequestIsReadAndTheFacesBesideItChangeTheAgent() async throws {
            let long = AgentCommand((1...40).map { "echo \($0)" }.joined(separator: "\n"))
            let (island, host) = try await open(agents(asking: web, subject: .permission(AgentToolCall(name: "Bash", subject: "x", stage: .command(long)), warning: nil)))
            defer { island.close() }
            func place(_ x: Double, _ y: Double) -> NSPoint { host.convert(NSPoint(x: host.bounds.midX + x, y: host.bounds.maxY - y), to: nil) }
            var trackpad = Trackpad(naturalScrolling: true)
            for event in try trackpad.gesture(x: 0, y: -14, steps: 10) { #expect(host.scrolled(event, at: place(-60, 130)), "the scroll view would take the next gesture too") }
            #expect(island.controller.model.isExpanded && island.controller.model.presentation.agentInView == web)
            for event in try trackpad.gesture(x: 0, y: -14, steps: 10) { host.scrolled(event, at: place(215, 130)) }
            #expect(island.controller.model.isExpanded && island.controller.model.presentation.agentInView == docs)
        }
    }
}

/// The real island drawn off screen, open on the agents' page. The frames of a glide and the model's timers wait for the test.
@MainActor
@Suite("Agents under the fingers")
struct AgentSwipeViewTests {
    @MainActor
    private final class Island {
        let island: DrawnIsland
        private var drawFrame: ((TimeInterval) -> Void)?
        private var timers: [DispatchWorkItem] = []
        private var time: TimeInterval = 100
        var controller: IslandController { island.controller }
        var distance: Double { IslandLayout.agentDistance(openSize: controller.layout.openSize) }

        init(_ activity: Activity = agents(), motion: MotionSystem = MotionSystem(), openSize: OpenSize = .standard) {
            island = DrawnIsland(MotionSystem(), height: 320)
            controller.updateMotion(motion)
            controller.updateOpenSize(openSize)
            controller.watchClicks = { _ in nil }
            controller.after = { [weak self] _, work in self?.timers.append(work) }
            controller.everyFrame = { [weak self] draw in
                self?.drawFrame = draw
                return { self?.drawFrame = nil }
            }
            controller.send(.upsert(activity, alert: false))
            controller.send(.pointerEntered)
            controller.send(.command(.expand))
            controller.send(.selectPage(.activity(activity.id)))
        }

        func close() { island.close() }

        func rest() async throws -> DrawnIsland.Picture {
            await until(looks: 300) { controller.pendingWork == 0 }
            try await island.settle()
            return try island.picture()
        }

        /// How that agent's card looks when nothing moves.
        static func rest(on agent: AgentSessionKey, _ activity: Activity = agents(), openSize: OpenSize = .standard) async throws -> DrawnIsland.Picture {
            guard case .agents(let board) = activity.content else { fatalError() }
            var activity = activity
            activity.content = .agents(board.showing(agent))
            let island = Island(activity, openSize: openSize)
            defer { island.close() }
            return try await island.rest()
        }

        func down() { controller.agentSwipeBegan(at: time) }

        func move(_ y: Double) {
            time += 0.05
            controller.send(.agentSwipe(.moved(x: 0, y: y, at: time)))
        }

        func lift() { controller.send(.agentSwipe(.lifted(at: time))) }

        /// Draws the frame in which the card has that many points left to go.
        func glide(untilLeft points: Double) {
            guard case .settling(let settle) = controller.model.agentSwipe else { return }
            var early = 0.0, late = settle.glide.duration
            for _ in 0..<60 {
                let middle = (early + late) / 2
                if abs(settle.glide.offset(at: middle)) * distance > points { early = middle } else { late = middle }
            }
            drawFrame?(late)
        }

        func runTimers() {
            let due = timers
            timers = []
            due.forEach { $0.perform() }
        }

        /// Where the cards' part of the page differs from these cards at rest, moved down by so many points, with black
        /// between them. Not at its ends while something moves: there the cards go out of sight softly.
        func stray(_ cards: [(rest: DrawnIsland.Picture, movedBy: Double)]) async throws -> CGRect? {
            try await Task.sleep(for: .milliseconds(20))
            let drawn = try island.picture(), scale = drawn.scale, size = controller.layout.openSize
            let half = controller.state.geometry.width / 2 - size.scale(IslandLayout.pageInset)
            let columns = -half..<(half - size.scale(IslandLayout.agentFaces + IslandLayout.agentFacesGap))
            let top = controller.layout.notch.height + size.scale(IslandLayout.pageTop), body = distance - size.scale(IslandLayout.pageBottom)
            let soft = cards.count > 1 || cards[0].movedBy != 0 ? size.scale(IslandLayout.pageBottom) + 1 : 0
            // Pip's ear stands a little above its card, and a card is drawn in whole pixels.
            let above = size.scale(IslandLayout.pageTop)
            let cards = cards.map { (rest: $0.rest, movedBy: ($0.movedBy * scale).rounded() / scale) }
            var stray = CGRect.null
            for y in stride(from: top + soft, to: top + body - soft, by: 1 / scale) {
                let card = cards.first { (top - above..<top + body).contains(y - $0.movedBy) }
                if let card, drawn.row(y, columns) == card.rest.row(y - card.movedBy, columns) { continue }
                for x in stride(from: columns.lowerBound, to: columns.upperBound, by: 1) {
                    let seen = drawn.light(x: x, y: y), wanted = card.map { $0.rest.light(x: x, y: y - $0.movedBy) } ?? 0
                    if abs(seen - wanted) > 24 { stray = stray.union(CGRect(x: x, y: y, width: 1, height: 1)) }
                }
            }
            return stray.isNull ? nil : stray
        }

        /// How far down the light behind the faces is, in faces.
        func lit() throws -> Double {
            let picture = try island.picture(), size = controller.layout.openSize
            let x = controller.state.geometry.width / 2 - size.scale(IslandLayout.pageInset + IslandLayout.agentFaces - 2.5)
            let top = controller.layout.notch.height + size.scale(IslandLayout.pageTop)
            let rows = stride(from: top, to: top + distance, by: 1 / picture.scale).filter { picture.light(x: x, y: $0) > 20 }
            return ((rows.first! + rows.last!) / 2 - top - size.scale(17)) / size.scale(38)
        }
    }

    /// In every frame of a drag and of the glide after it, the page shows the two cards one above the other, each the
    /// same picture as at rest, also its Pip, which the closed island shares with it.
    @Test(arguments: OpenSize.allCases)
    func everyFrameIsTheTwoCardsOneAboveTheOther(openSize: OpenSize) async throws {
        let arriving = try await Island.rest(on: web, openSize: openSize)
        let island = Island(openSize: openSize)
        defer { island.close() }
        let leaving = try await island.rest()
        #expect(abs(try island.lit()) < 0.1)
        island.down()
        // The first ten points only tell the direction.
        island.move(-10)
        for moved in [30.0, 60, 90, 120] {
            island.move(-30)
            #expect(try await island.stray([(leaving, -moved), (arriving, island.distance - moved)]) == nil, "held at \(moved)")
            #expect(abs(try island.lit() - moved / island.distance) < 0.1)
        }
        island.lift()
        #expect(island.controller.model.presentation.agentInView == web)
        for left in [60.0, 20, 5, 0] {
            island.glide(untilLeft: left)
            #expect(try await island.stray([(arriving, left), (leaving, left - island.distance)]) == nil, "gliding, \(left) left")
        }
        island.runTimers()
        #expect(island.controller.model.agentSwipe == .idle && island.controller.state.agentSlide == nil)
        let landed = try await island.rest()
        #expect(landed.pixels == arriving.pixels)
        #expect(try await island.stray([(arriving, 0)]) == nil)
        #expect(abs(try island.lit() - 1) < 0.1)
    }

    /// Past the first agent there is nothing, so the card gives way a little and comes back.
    @Test func pullingPastTheEndOnlyMovesTheCard() async throws {
        let island = Island()
        defer { island.close() }
        let rest = try await island.rest()
        island.down()
        island.move(10)
        let share = 12 / island.distance
        island.move((1 / (1 - share) - 1) / 0.55 * island.distance)
        try #require(abs(island.controller.state.agentSlide!.offset * island.distance - 12) < 1e-6)
        #expect(try await island.stray([(rest, 12)]) == nil)
        #expect(abs(try island.lit()) < 0.1)
        island.lift()
        for left in [6.0, 0] {
            island.glide(untilLeft: left)
            #expect(try await island.stray([(rest, left)]) == nil)
        }
        island.runTimers()
        #expect(try await island.rest().pixels == rest.pixels)
        #expect(island.controller.model.isExpanded && island.controller.model.presentation.agentInView == lilt)
    }

    @Test func aFaceClickedSlidesInItsCardFromItsSide() async throws {
        let arriving = try await Island.rest(on: docs)
        let island = Island()
        defer { island.close() }
        let leaving = try await island.rest()
        island.controller.send(.showAgent(docs, drawn: 0))
        for left in [140.0, 80, 30] {
            island.glide(untilLeft: left)
            #expect(try await island.stray([(arriving, left), (leaving, left - island.distance)]) == nil, "\(left) left")
        }
        island.runTimers()
        #expect(try await island.rest().pixels == arriving.pixels)
    }

    @Test func withReduceMotionNothingSlidesAndOneSwipeChangesOneAgent() async throws {
        let island = Island(motion: MotionSystem(reduceMotion: true))
        defer { island.close() }
        let rest = try await island.rest()
        island.down()
        for _ in 0..<12 { island.move(-10) }
        #expect(try await island.stray([(rest, 0)]) == nil)
        #expect(abs(try island.lit()) < 0.1)
        island.lift()
        #expect(island.controller.model.presentation.agentInView == web && island.controller.state.agentSlide == nil)
        island.runTimers()
        _ = try await island.rest()
        #expect(abs(try island.lit() - 1) < 0.1)
    }
}
