import AppKit
import LiltCore
import Testing
@testable import Lilt

/// Pieces through the real controllers and windows, on a desk far off screen, with a hand, a clock and frames that
/// the test moves.
@MainActor
@Suite("Pieces outside the island", .serialized)
struct PieceControllerTests {
    @MainActor
    final class Rig {
        static let left = -30_000.0, top = 900.0
        let island: IslandController
        let pieces: PieceController
        let host: ActivityHost
        let actions = IslandActions()
        let defaults: MemoryDefaults
        var hand = NSPoint.zero
        var isPressed = false
        var displays = 1
        var sounds: [SoundCue] = []
        private var draws: [ObjectIdentifier: (TimeInterval) -> Void] = [:]
        private(set) var waiting: [DispatchWorkItem] = []

        init(motion: MotionSystem = MotionSystem(), defaults: MemoryDefaults = MemoryDefaults()) {
            self.defaults = defaults
            island = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: motion)
            island.watchClicks = { _ in nil }
            host = ActivityHost(controller: island)
            pieces = PieceController(controller: island, actions: actions, artwork: ArtworkProvider(), defaults: defaults)
            pieces.islandFrame = { [island] in
                let size = island.canvasSize
                return NSRect(x: Self.left + 720 - size.width / 2, y: Self.top - size.height, width: size.width, height: size.height)
            }
            pieces.desk = { [unowned self] in
                let main = PieceRoom(display: "main", bounds: CGRect(x: Self.left, y: 0, width: 1440, height: 900), frame: CGRect(x: Self.left, y: 32, width: 1440, height: 800))
                let side = PieceRoom(display: "side", bounds: CGRect(x: Self.left + 1440, y: 0, width: 1920, height: 1080), frame: CGRect(x: Self.left + 1440, y: 24, width: 1920, height: 1056))
                return PieceController.Desk(rooms: displays == 1 ? [main] : [main, side], home: "main", top: Self.top)
            }
            pieces.mouse = { [unowned self] in hand }
            pieces.buttons = { [unowned self] in isPressed ? 1 : 0 }
            pieces.everyFrame = { [unowned self] view, draw in
                let id = ObjectIdentifier(view)
                draws[id] = draw
                return { [weak self] in self?.draws[id] = nil }
            }
            pieces.after = { [unowned self] _, work in waiting.append(work) }
            island.onModelChange = { [unowned self] in pieces.sync($0) }
            island.onPieceAlert = { [unowned self] in pieces.alert($0, $1) }
            island.onSound = { [unowned self] in sounds.append($0) }
        }

        func close() { for piece in pieces.pieces { piece.panel.orderOut(nil); piece.neckPanel?.orderOut(nil) } }

        var isIdle: Bool { draws.isEmpty }
        func frames(_ count: Int) { for _ in 0..<count { for draw in Array(draws.values) { draw(1 / 120) } } }
        func settle() { for _ in 0..<600 where !isIdle { frames(1) } }
        func runWaiting() { let work = waiting; waiting = []; work.forEach { if !$0.isCancelled { $0.perform() } } }

        /// From the middle of the notch, with y going down.
        func point(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: Self.left + 720 + x, y: Self.top - y) }

        func press(_ id: ActivityID, at place: (Double, Double) = (0, 16), click: IslandEvent? = .clicked) {
            hand = point(place.0, place.1)
            isPressed = true
            if let click { island.send(click) }
            pieces.pressed(id, click: click)
        }

        func drag(to x: Double, _ y: Double, over count: Int = 30) {
            let from = hand, to = point(x, y)
            for step in 1...count {
                hand = NSPoint(x: from.x + (to.x - from.x) * Double(step) / Double(count), y: from.y + (to.y - from.y) * Double(step) / Double(count))
                pieces.pressMoved()
                frames(1)
            }
        }

        func hold(_ count: Int = 40) { frames(count) }
        func letGo() { isPressed = false; pieces.pressEnded(); frames(1) }

        func music(isPlaying: Bool = true) {
            host.upsert(Activity(id: "nowplaying", source: "nowplaying", priority: .ambient, content: .nowPlaying(NowPlayingContent(
                title: "Golden Hour", artist: "The Paper Lanterns", album: "Low Sun", sourceBundleID: nil, isPlaying: isPlaying,
                duration: 214, elapsed: 83, elapsedAnchor: Date(timeIntervalSince1970: 1_800_000_000), artworkID: nil)), startedAt: Date(timeIntervalSince1970: 1_800_000_000)))
        }

        func timer(_ id: ActivityID = "tea", phase: TimerContent.Phase = .paused(remaining: 90), startedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
            host.upsert(Activity(id: id, source: "timer", priority: .active, content: .timer(TimerContent(label: "Tea", duration: 240, phase: phase)), startedAt: startedAt))
        }

        func ask(_ command: String?) {
            var ledger = AgentLedger()
            let folder = "/Users/me/code/lilt"
            func hook(_ payload: [String: Any]) {
                guard let data = try? JSONSerialization.data(withJSONObject: ["agent": "claude", "cwd": folder, "payload": payload]),
                      let event = AgentHookProtocol.parse(data: data, now: Date(timeIntervalSince1970: 1_800_000_000)) else { return }
                for effect in ledger.reduce(.hook(event, requestID: "one", isInFront: false), now: Date(timeIntervalSince1970: 1_800_000_000)) {
                    if case .publish(let activity, let alert) = effect { host.upsert(activity, alert: alert) }
                }
            }
            hook(["hook_event_name": "UserPromptSubmit", "session_id": "s", "prompt": "Tidy up"])
            hook(["hook_event_name": "PostToolUse", "session_id": "s", "tool_name": "TodoWrite", "tool_use_id": "t", "tool_input": ["todos": ["Read the plan", "Write it"].map { ["content": $0, "status": "pending"] }]])
            if let command { hook(["hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "Bash", "tool_input": ["command": command]]) }
        }
    }

    private func floating(_ rig: Rig, _ id: ActivityID) { rig.pieces.float(id); rig.settle() }

    @Test func aPullTakesTheActivityOutAndAThrowPutsItInACorner() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 40, 60)
        let piece = try #require(rig.pieces.pieces.first)
        #expect(piece.motion.state == .tied)
        #expect(piece.state.form == .drop && !piece.state.isLoose)
        #expect(rig.island.model.presentation == .dormant, "It is in one place")
        rig.drag(to: 200, 300)
        #expect(piece.motion.state == .held)
        #expect(piece.state.form == .card && piece.state.isLoose)
        #expect(rig.sounds.last == .pin)
        rig.drag(to: 300, 420, over: 3)
        rig.letGo()
        #expect(piece.place == PiecePlace(display: "main", x: 1, y: 1))
        rig.settle()
        #expect(rig.isIdle, "Nothing runs once it rests")
        #expect(piece.neckPanel == nil)
        // The card's lower right corner, 14 points from the edges that the Dock leaves.
        let right = piece.motion.center.x + piece.state.offset.width + piece.state.shape.width / 2
        let bottom = piece.motion.center.y + piece.state.offset.height + piece.state.shape.height / 2
        #expect(abs(right - (Rig.left + 1440 - 14)) < 0.5 && abs(bottom - (832 - 14)) < 0.5)
        #expect(piece.panel.level == .floating && !piece.panel.canBecomeKey)
    }

    @Test func letGoBeforeItComesOffItGoesBackIn() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 10, 90)
        rig.letGo()
        rig.settle()
        #expect(rig.pieces.pieces.isEmpty && rig.island.model.activities.loose.isEmpty && rig.isIdle)
        #expect(rig.island.model.presentation.kind == .compact)
        #expect(rig.defaults.data(forKey: "pieces").map { PieceBook(data: $0).entries.isEmpty } ?? true)
    }

    @Test func aClickWhoseHandSlipsIsAClick() {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        // Too little to be a pull at all.
        rig.press("nowplaying")
        rig.drag(to: 5, 20)
        rig.letGo()
        #expect(rig.pieces.pieces.isEmpty && rig.island.model.isExpanded)
        rig.island.send(.command(.collapse))
        // A little more: it comes out a bit, and the island opens after all.
        rig.press("nowplaying")
        rig.drag(to: 4, 34)
        rig.letGo()
        #expect(rig.pieces.pieces.isEmpty && rig.island.model.isExpanded)
    }

    @Test func aPressThatGoesUpPullsNothing() {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 0, -40)
        #expect(rig.pieces.pieces.isEmpty)
    }

    @Test func itIsThrownBackIntoTheNotch() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        rig.hand = NSPoint(x: piece.motion.center.x, y: Rig.top - piece.motion.center.y)
        rig.isPressed = true
        piece.host.mouseDown(with: .init())
        rig.hand.x -= 5
        piece.host.dragged()
        #expect(piece.motion.state == .held)
        rig.drag(to: 40, 420)
        rig.drag(to: 10, 250, over: 6)
        rig.letGo()
        #expect(piece.isGoingHome)
        rig.settle()
        #expect(rig.pieces.pieces.isEmpty && rig.isIdle)
        #expect(rig.island.model.presentation.kind == .compact)
        #expect(rig.sounds.last == .drop)
    }

    @Test func aDockedPieceIsReleasedBeforeItsTimeout() {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        weak var piece = rig.pieces.pieces.first
        #expect(piece != nil)
        rig.pieces.dockAll()
        rig.settle()
        #expect(rig.pieces.pieces.isEmpty)
        #expect(piece == nil)
    }

    @Test func puttingMusicBackLastsUnlessItIsCaught() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        func saved() -> PieceBook.Entry? { PieceBook(data: rig.defaults.data(forKey: "pieces"))["nowplaying"] }
        let before = try #require(saved())
        rig.pieces.dockAll()
        #expect(piece.isGoingHome && saved() == nil)
        rig.hand = NSPoint(x: piece.panel.frame.midX, y: piece.panel.frame.midY)
        rig.isPressed = true
        piece.host.mouseDown(with: .init())
        rig.runWaiting()
        #expect(piece.motion.isInHand && saved() == before)
        rig.letGo()
        rig.settle()
        rig.pieces.dockAll()
        rig.host.end("nowplaying")
        rig.music()
        #expect(rig.pieces.pieces.isEmpty)
    }

    @Test func itIsCaughtInFlight() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.pieces.float("nowplaying")
        rig.frames(12)
        let piece = try #require(rig.pieces.pieces.first), before = piece.motion.center
        rig.hand = NSPoint(x: before.x, y: Rig.top - before.y)
        rig.isPressed = true
        piece.host.mouseDown(with: .init())
        #expect(piece.motion.isInHand)
        rig.frames(1)
        #expect(hypot(piece.motion.center.x - before.x, piece.motion.center.y - before.y) < 14, "It does not jump")
        rig.hold()
        #expect(hypot(piece.motion.center.x - before.x, piece.motion.center.y - before.y) < 1)
    }

    @Test func itIsThereAgainAfterARestart() throws {
        let defaults = MemoryDefaults(), first = Rig(defaults: defaults)
        first.timer("a1")
        floating(first, "a1")
        let piece = try #require(first.pieces.pieces.first), center = piece.motion.center
        first.pieces.setForm(piece, .full)
        first.settle()
        first.close()
        // Timers have other IDs after a restart.
        let second = Rig(defaults: defaults)
        defer { second.close() }
        second.timer("b7")
        let again = try #require(second.pieces.pieces.first)
        #expect(again.id == "b7" && again.state.form == .full && again.motion.isSettled && second.isIdle && again.panel.level == .floating)
        #expect(hypot(again.motion.center.x - center.x, again.motion.center.y - center.y) < 1)
        #expect(second.island.model.presentation == .dormant)
    }

    @Test func aTimerThatIsOverLeavesNothingAndMusicComesBackWhereItWas() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.timer()
        rig.music()
        floating(rig, "tea")
        floating(rig, "nowplaying")
        let place = try #require(rig.pieces.pieces.last?.motion.center)
        rig.host.end("tea")
        rig.host.end("nowplaying")
        #expect(rig.pieces.pieces.isEmpty)
        rig.timer("other", startedAt: Date(timeIntervalSince1970: 1_800_000_500))
        rig.music()
        #expect(rig.pieces.pieces.map(\.id) == ["nowplaying"])
        #expect(abs(rig.pieces.pieces[0].motion.center.x - place.x) < 1)
    }

    @Test func piecesDoNotLieOnEachOtherAndMoveUpWhenOneLeaves() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.timer()
        rig.music()
        floating(rig, "tea")
        floating(rig, "nowplaying")
        let first = rig.pieces.pieces[0], second = rig.pieces.pieces[1]
        #expect(abs(first.motion.center.y - second.motion.center.y) >= PieceShape.card.height)
        let bottom = first.motion.center.y
        rig.host.end("tea")
        rig.settle()
        #expect(abs(second.motion.center.y - bottom) < 1)
    }

    @Test func anAgentThatAsksOpensToItsFullSizeAndOnlyThereCanBeAnswered() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.ask(nil)
        floating(rig, AgentLedger.activityID)
        let piece = try #require(rig.pieces.pieces.first)
        #expect(piece.state.form == .card)
        rig.island.uptime = { 100 }
        rig.ask("rm -rf build")
        #expect(piece.state.form == .full && piece.form == .card)
        #expect(!rig.host.canAnswer(piece.id), "A press meant for something else does not answer")
        #expect(rig.island.model.presentation == .dormant)
        rig.pieces.resize(piece)
        #expect(piece.state.form == .card, "It stays small once it was made small")
    }

    @Test func aRequestFitsBesideAFullStackBeforeItCanBeAnswered() throws {
        let rig = Rig()
        defer { rig.close() }
        var desk = rig.pieces.desk()
        desk.rooms[0].frame = CGRect(x: Rig.left, y: 24, width: 1440, height: 676)
        rig.pieces.desk = { desk }
        for index in 0..<6 {
            let id = ActivityID("tea-\(index)")
            rig.timer(id, startedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)))
            floating(rig, id)
        }
        rig.ask(nil)
        floating(rig, AgentLedger.activityID)
        let piece = try #require(rig.pieces.pieces.last)
        rig.island.uptime = { 100 }
        rig.ask("make")
        rig.island.uptime = { 101 }
        #expect(!rig.host.canAnswer(piece.id))
        rig.settle()
        let top = piece.motion.center.y + piece.state.offset.height - piece.state.shape.height / 2
        #expect(piece.state.form == .full && top >= 24 && top + piece.state.shape.height <= 700)
        #expect(!rig.host.canAnswer(piece.id), "It only just came to rest")
        rig.island.uptime = { 101.5 }
        #expect(rig.host.canAnswer(piece.id))
        desk.rooms[0].frame.size.height = 150
        rig.pieces.screensChanged()
        rig.settle()
        #expect(!rig.host.canAnswer(piece.id))
    }

    /// A piece never takes the keyboard, so a button for words would do nothing. Its lists open all the same.
    @Test func theAgentsPageOfAPieceOpensItsListsAndOffersNoReply() async throws {
        let rig = Rig()
        defer { rig.close() }
        rig.ask(nil)
        floating(rig, AgentLedger.activityID)
        let piece = try #require(rig.pieces.pieces.first)
        guard case .agents(let board) = piece.state.activity.content else {
            Issue.record("It holds no agents.")
            return
        }
        #expect(board.front.reach == .nextStep)
        rig.pieces.setForm(piece, .full)
        rig.settle()
        let words = await SpokenElement.all(in: piece.host).map(\.words)
        #expect(words.contains { $0.contains("lilt") }, "\(words)")
        #expect(!words.contains { $0.contains("Tell Claude") }, "\(words)")
        let toDo = try #require(await SpokenElement.all(in: piece.host).first { $0.words.contains("0 of 2") }, "\(words)")
        _ = toDo.node.perform(NSSelectorFromString("accessibilityPerformPress"))
        await until { piece.host.fittingSize.width > 0 }
        let open = await SpokenElement.all(in: piece.host).map(\.words)
        #expect(open.contains { $0.contains("Read the plan") }, "\(open)")
    }

    /// The music lies over the request for lack of room. Once it is gone the request comes into view, and a press just then was for the music.
    @Test func aRequestThatWasCoveredCountsAsNew() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.ask(nil)
        floating(rig, AgentLedger.activityID)
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first { $0.id == AgentLedger.activityID })
        let full = piece.state.activity.pieceShape(.full)
        var desk = rig.pieces.desk()
        desk.rooms[0].frame = CGRect(x: Rig.left, y: 24, width: full.width + 40, height: full.height + 40)
        rig.pieces.desk = { desk }
        rig.island.uptime = { 100 }
        rig.ask("make")
        rig.pieces.screensChanged()
        rig.settle()
        rig.island.uptime = { 110 }
        #expect(piece.state.form == .full && !rig.host.canAnswer(piece.id))
        rig.host.end("nowplaying")
        rig.settle()
        #expect(!rig.host.canAnswer(piece.id))
        rig.island.uptime = { 110.5 }
        #expect(rig.host.canAnswer(piece.id))
    }

    @Test func volumeDoesNotDelayAnAnswerOnAPiece() {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.ask(nil)
        floating(rig, AgentLedger.activityID)
        rig.island.uptime = { 100 }
        rig.ask("make")
        rig.settle()
        rig.island.uptime = { 101 }
        rig.host.hud(HUDState(kind: .volume, level: 0.5))
        #expect(!rig.host.canAnswer("nowplaying"))
        #expect(rig.host.canAnswer(AgentLedger.activityID))
        rig.island.uptime = { 102 }
        rig.island.send(.suppress(.userHidden, true))
        rig.island.send(.suppress(.userHidden, false))
        #expect(!rig.host.canAnswer(AgentLedger.activityID))
        rig.island.uptime = { 102.5 }
        #expect(rig.host.canAnswer(AgentLedger.activityID))
    }

    @Test func thePointerOpensADropAndLeavingClosesIt() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        rig.pieces.setForm(piece, .drop)
        rig.settle()
        rig.hand = NSPoint(x: piece.motion.center.x, y: Rig.top - piece.motion.center.y)
        piece.host.pointerMayHaveMoved()
        #expect(piece.state.isUnderPointer && piece.state.form == .drop)
        rig.runWaiting()
        #expect(piece.state.form == .card && piece.form == .drop)
        rig.hand.x = piece.panel.frame.midX + piece.state.offset.width + piece.state.shape.width / 2 + 1
        piece.host.mouseExited(with: .init())
        rig.runWaiting()
        #expect(piece.state.form == .drop && !piece.state.isUnderPointer)
        #expect(rig.isIdle)
    }

    /// Its page is not in the island, so the page's shortcut opens the piece.
    @Test func theKeysOfItsPageOpenThePieceForAWhile() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        #expect(!rig.pieces.show("nowplaying"))
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        rig.pieces.setForm(piece, .drop)
        rig.settle()
        #expect(rig.pieces.show("nowplaying"))
        #expect(piece.state.form == .full && piece.form == .drop)
        // News that comes now does not make it smaller.
        rig.pieces.alert("nowplaying", nil)
        #expect(piece.state.form == .full)
        rig.runWaiting()
        #expect(piece.state.form == .drop)
        _ = rig.pieces.show("nowplaying")
        _ = rig.pieces.show("nowplaying")
        #expect(piece.state.form == .drop)
        rig.runWaiting()
        rig.settle()
        #expect(piece.state.form == .drop && rig.isIdle)
    }

    @Test func theButtonsAppearUnderTheHandThatLetGo() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 0, 400)
        rig.hold()
        rig.letGo()
        rig.settle()
        let piece = try #require(rig.pieces.pieces.first)
        #expect(piece.state.isUnderPointer)
        rig.hand.x += 100
        rig.pieces.setForm(piece, .drop)
        #expect(!piece.state.isUnderPointer)
        rig.pieces.setForm(piece, .card)
        #expect(piece.state.isUnderPointer)
    }

    /// Whoever only moves a disc wants it small. It opens when the pointer comes back to it.
    @Test func aDiscStaysOneUnderTheHandThatPutItThere() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        rig.pieces.setForm(piece, .drop)
        rig.settle()
        rig.hand = NSPoint(x: piece.panel.frame.midX + piece.state.offset.width, y: piece.panel.frame.midY - piece.state.offset.height)
        rig.isPressed = true
        piece.host.mouseDown(with: .init())
        rig.hand.x -= 200
        piece.host.dragged()
        rig.hold()
        rig.letGo()
        rig.settle()
        rig.runWaiting()
        #expect(piece.state.isUnderPointer && piece.state.form == .drop)
        let place = rig.hand
        rig.hand.y += 300
        piece.host.pointerMayHaveMoved()
        rig.hand = place
        piece.host.pointerMayHaveMoved()
        rig.runWaiting()
        #expect(piece.state.form == .card)
    }

    @Test func aPieceHidesAsItCrossesOntoTheFullscreenDisplay() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.displays = 2
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 1200, 400)
        rig.hold()
        let piece = try #require(rig.pieces.pieces.first)
        rig.island.send(.suppress(.fullscreen, true))
        #expect(piece.panel.isVisible)
        rig.drag(to: 0, 400)
        #expect(piece.isHidden && !piece.panel.isVisible)
        rig.drag(to: 1200, 400)
        #expect(!piece.isHidden && piece.panel.isVisible)
        rig.drag(to: 0, 400)
        rig.hold()
        rig.letGo()
        rig.settle()
        #expect(piece.motion.isSettled && !piece.panel.isVisible)
    }

    @Test func aDisplayThatIsGoneLendsItsPieces() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.displays = 2
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 60, 300)
        rig.drag(to: 2_400, 900)
        rig.hold()
        rig.letGo()
        rig.settle()
        let piece = try #require(rig.pieces.pieces.first), there = piece.motion.center
        #expect(piece.place?.display == "side" && there.x > Rig.left + 1440)
        rig.displays = 1
        rig.pieces.screensChanged()
        rig.settle()
        #expect(piece.motion.center.x < Rig.left + 1440 && piece.motion.center.y < 832)
        rig.displays = 2
        rig.pieces.screensChanged()
        rig.settle()
        #expect(hypot(piece.motion.center.x - there.x, piece.motion.center.y - there.y) < 1)
    }

    @Test func hiddenWithTheIsland() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        floating(rig, "nowplaying")
        let piece = try #require(rig.pieces.pieces.first)
        for reason in [Suppression.userHidden, .asleep] {
            rig.island.send(.suppress(reason, true))
            #expect(piece.isHidden && !piece.panel.isVisible)
            rig.island.send(.suppress(reason, false))
            #expect(!piece.isHidden && piece.panel.isVisible)
        }
        // The island makes way for a click on the menu bar, where no piece is.
        rig.island.send(.suppress(.steppedAside, true))
        #expect(!piece.isHidden)
        rig.island.send(.suppress(.steppedAside, false))
        rig.island.send(.suppress(.fullscreen, true))
        #expect(piece.isHidden)
        rig.pieces.dockAll()
        rig.settle()
        #expect(rig.pieces.pieces.isEmpty && rig.island.model.activities.loose.isEmpty)
    }

    /// What was put away stays small when something else happens, and a new request opens it again.
    @Test func aRequestPutAwayStaysAway() throws {
        let rig = Rig()
        defer { rig.close() }
        var session = AgentSession(key: AgentSessionKey(agent: .claude, id: "a"), project: "site", startedAt: Date())
        func tell(_ asks: String...) {
            session.requests = asks.map { AgentRequest(id: $0, subject: .plan("Go")) }
            rig.host.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                     content: .agents(AgentBoard(sessions: [session], focus: session.key)), startedAt: Date()), alert: true)
        }
        tell("one")
        floating(rig, AgentLedger.activityID)
        let piece = try #require(rig.pieces.pieces.first)
        tell("two")
        #expect(piece.state.form == .full)
        rig.pieces.setForm(piece, .card)
        tell("two")
        #expect(piece.state.form == .card)
        tell("three", "four")
        #expect(piece.state.form == .full)
        // Another takes the place of one that was answered behind it.
        rig.pieces.setForm(piece, .card)
        tell("three")
        #expect(piece.state.form == .card)
        tell("three", "five")
        #expect(piece.state.form == .full)
    }

    /// A timer that ended while Lilt was closed, and an agent whose first word is a request.
    @Test func theFirstNewsAfterARelaunchIsShownByThePiece() {
        let defaults = MemoryDefaults(), first = Rig(defaults: defaults), start = Date(timeIntervalSince1970: 1_800_000_000)
        var session = AgentSession(key: AgentSessionKey(agent: .claude, id: "a"), project: "site", startedAt: start)
        func agents() -> Activity {
            Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent, content: .agents(AgentBoard(sessions: [session], focus: session.key)), startedAt: start)
        }
        first.timer(startedAt: start)
        first.host.upsert(agents())
        for id in ["tea", AgentLedger.activityID] {
            floating(first, id)
            first.pieces.setForm(first.pieces.pieces.last!, .drop)
        }
        first.close()

        let second = Rig(defaults: defaults)
        defer { second.close() }
        session.requests = [AgentRequest(id: "r", subject: .plan("Go"))]
        second.host.upsert(agents(), alert: true)
        second.host.upsert(Activity(id: "tea-2", source: "timer", priority: .urgent,
                                    content: .timer(TimerContent(label: "Tea", duration: 240, phase: .finished)), startedAt: start), alert: true)
        #expect(second.pieces.pieces.map(\.form) == [.drop, .drop])
        #expect(second.pieces.pieces.map(\.state.form) == [.full, .card])
        #expect(second.island.model.presentation == .dormant)
    }

    /// The first request after all agents had left while their piece floated opens it at once.
    @Test func anAgentThatComesBackAskingIsSeen() {
        let rig = Rig()
        defer { rig.close() }
        var session = AgentSession(key: AgentSessionKey(agent: .claude, id: "a"), project: "site", startedAt: Date())
        func agents() -> Activity {
            Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent, content: .agents(AgentBoard(sessions: [session], focus: session.key)), startedAt: Date())
        }
        rig.host.upsert(agents())
        floating(rig, AgentLedger.activityID)
        rig.host.end(AgentLedger.activityID)
        #expect(rig.pieces.pieces.isEmpty)
        session.requests = [AgentRequest(id: "r", subject: .plan("Go"))]
        rig.host.upsert(agents(), alert: true)
        #expect(rig.pieces.pieces.map(\.state.form) == [.full])
    }

    @Test func aHiddenPieceIsQuiet() {
        let rig = Rig()
        defer { rig.close() }
        let build = Activity(id: "build", source: "external", priority: .urgent, content: .generic(GenericContent(title: "Build failed", symbol: "hammer")), startedAt: Date())
        rig.host.upsert(build)
        floating(rig, "build")
        rig.host.upsert(build, alert: true)
        #expect(rig.sounds.last == .approval)
        rig.island.send(.suppress(.userHidden, true))
        rig.sounds = []
        rig.host.upsert(build, alert: true)
        #expect(rig.sounds.isEmpty)
    }

    @Test func hiddenWhileANeckHoldsItLeavesNoNeck() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 20, 100)
        let piece = try #require(rig.pieces.pieces.first), neck = try #require(piece.neckPanel)
        #expect(neck.isVisible)
        rig.island.send(.suppress(.userHidden, true))
        rig.frames(3)
        #expect(!neck.isVisible && piece.neckPanel == nil && !piece.panel.isVisible)
        rig.letGo()
        rig.settle()
        #expect(rig.isIdle)
    }

    @Test func withReduceMotionNothingStretchesOrFlies() async throws {
        let rig = Rig(motion: MotionSystem(reduceMotion: true))
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 40, 80)
        let piece = try #require(rig.pieces.pieces.first)
        #expect(piece.neckPanel == nil && piece.state.scale == 1)
        #expect(abs(piece.panel.frame.midX - rig.hand.x) < 1 && abs(piece.panel.frame.midY - rig.hand.y) < 1, "It is where the hand is")
        await until { piece.state.isShown }
        rig.drag(to: 300, 400)
        rig.hold()
        rig.letGo()
        #expect(rig.isIdle && !piece.state.isShown, "It goes out there and comes up in its place")
        let before = piece.panel.frame
        rig.runWaiting()
        #expect(piece.panel.frame != before && piece.motion.isSettled && rig.isIdle && piece.panel.level == .floating)
        rig.pieces.dockAll()
        #expect(rig.pieces.pieces.isEmpty)
    }

    @Test func aGrabDuringAFadeKeepsThePieceVisible() async throws {
        let rig = Rig(motion: MotionSystem(reduceMotion: true))
        defer { rig.close() }
        rig.music()
        rig.press("nowplaying")
        rig.drag(to: 300, 400)
        let piece = try #require(rig.pieces.pieces.first)
        await until { piece.state.isShown }
        rig.letGo()
        #expect(!piece.state.isShown)
        rig.isPressed = true
        piece.host.mouseDown(with: .init())
        rig.hand.x += 6
        piece.host.dragged()
        rig.runWaiting()
        #expect(piece.motion.isInHand && piece.state.isShown)
        rig.drag(to: 0, 400)
        rig.hold()
        rig.letGo()
        rig.runWaiting()
        rig.settle()
        await until { piece.state.isShown }
        #expect(piece.state.isShown && piece.motion.isSettled && piece.panel.isVisible)
    }

    @Test func aBreakTakesThePlaceOfTheFocusBlockBeforeIt() throws {
        let rig = Rig()
        defer { rig.close() }
        rig.timer("focus")
        floating(rig, "focus")
        let center = try #require(rig.pieces.pieces.first?.motion.center), entry = rig.pieces.entry(of: "focus")
        rig.host.end("focus")
        rig.timer("break", startedAt: Date(timeIntervalSince1970: 1_800_000_900))
        let took = rig.pieces.pass(to: "break", from: entry)
        #expect(took && rig.pieces.pieces.map(\.id) == ["break"])
        #expect(abs(rig.pieces.pieces[0].motion.center.x - center.x) < 1)
    }

    @Test func nothingIsMadeWhileNothingFloats() {
        let rig = Rig()
        rig.music()
        rig.timer()
        rig.press("tea")
        rig.letGo()
        #expect(rig.pieces.pieces.isEmpty && rig.isIdle && rig.waiting.isEmpty)
    }
}

extension PointerTests {
    /// Real mouse events: which of them move a piece, which press its buttons, and which pull it out.
    @MainActor
    @Suite("A press on a piece and on the island")
    struct PiecePresses {
        private func event(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }

        @Test func aSecondPressOfStopDoesNotUndoIt() async throws {
            let rig = PieceControllerTests.Rig()
            defer { rig.close() }
            rig.timer(phase: .running(endsAt: Date().addingTimeInterval(90)))
            let state = PieceState(activity: try #require(rig.host.activity("tea")))
            state.form = .card
            let view = PieceView(piece: state, island: rig.island.state, actions: rig.actions, artwork: ArtworkProvider(), commands: PieceCommands())
            let pointer = OffscreenPointer(view, size: CGSize(width: state.shape.width, height: state.shape.height))
            defer { pointer.close() }
            var undone = false
            rig.actions.endActivity = { [weak rig] id in
                rig?.timer(id, phase: .stopped(remaining: 90))
                if let stopped = rig?.host.activity(id) { state.activity = stopped }
            }
            rig.actions.undoTimer = { undone = true }
            let stop = try #require(await pointer.spoken().first { $0.words == "Stop Tea" })
            let area = pointer.area(of: stop)
            let point = CGPoint(x: area.midX, y: area.midY)
            await pointer.click(point)
            let undo = try #require(await pointer.spoken().first { $0.words == "Undo stopping Tea" })
            await pointer.click(point)
            #expect(!undone)
            let button = pointer.area(of: undo)
            #expect(!button.contains(point))
            await pointer.click(CGPoint(x: button.midX, y: button.midY))
            #expect(undone)
        }

        @Test func theButtonsPressAndTheRestIsAHandle() async throws {
            let rig = PieceControllerTests.Rig()
            defer { rig.close() }
            var commands: [MediaCommand] = []
            rig.actions.media = { commands.append($0) }
            rig.music()
            rig.pieces.float("nowplaying")
            rig.settle()
            let piece = try #require(rig.pieces.pieces.first)
            await until { piece.state.isShown }
            try await Task.sleep(for: .milliseconds(700))
            piece.host.layoutSubtreeIfNeeded()
            let size = piece.panel.frame.size, shape = piece.state.shape
            /// From the card's upper left corner.
            func place(_ x: Double, _ y: Double) -> NSPoint {
                NSPoint(x: size.width / 2 + piece.state.offset.width - shape.width / 2 + x, y: size.height / 2 - piece.state.offset.height + shape.height / 2 - y)
            }
            let play = place(132, 60)
            rig.hand = piece.panel.convertPoint(toScreen: play)
            piece.panel.sendEvent(try event(.leftMouseDown, play, in: piece.panel))
            try await Task.sleep(for: .milliseconds(30))
            piece.panel.sendEvent(try event(.leftMouseUp, play, in: piece.panel))
            await until { !commands.isEmpty }
            #expect(commands == [.togglePlayPause])
            #expect(!piece.motion.isInHand && piece.form == .card)

            for spot in [place(40, 42), place(200, 20), place(250, 70)] {
                rig.hand = piece.panel.convertPoint(toScreen: spot)
                rig.isPressed = true
                piece.panel.sendEvent(try event(.leftMouseDown, spot, in: piece.panel))
                rig.hand.x -= 8
                piece.host.dragged()
                #expect(piece.motion.isInHand, "\(spot)")
                rig.isPressed = false
                rig.settle()
            }
            // Outside the round corner is nothing of Lilt's.
            #expect(piece.host.hitTest(place(1, 1)) == nil && piece.host.hitTest(place(-20, 40)) == nil)
        }

        @Test func voiceOverCanFloatAnActivityAndPutItBack() throws {
            let rig = PieceControllerTests.Rig()
            defer { rig.close() }
            let host = IslandHostView(controller: rig.island, actions: rig.actions, artwork: ArtworkProvider())
            host.onFloat = { id in
                if let id { rig.pieces.float(id) } else { rig.pieces.dockAll() }
            }
            rig.music()
            rig.island.send(.command(.expand))
            rig.island.send(.selectPage(.activity("nowplaying")))
            #expect(host.isAccessibilityElement())
            let actions = try #require(host.accessibilityCustomActions())
            #expect(actions.map(\.name) == ["Float Activity"])
            let float = try #require(actions.first?.handler)
            #expect(float())
            rig.settle()
            #expect(rig.pieces.pieces.map(\.id) == ["nowplaying"])
            rig.island.send(.command(.expand))
            rig.island.send(.selectPage(.home))
            let back = try #require(host.accessibilityCustomActions())
            #expect(back.map(\.name) == ["Put All Back"])
            #expect(!float())
            let putBack = try #require(back.first?.handler)
            #expect(putBack())
            rig.settle()
            #expect(rig.pieces.pieces.isEmpty)
        }

        @Test func thePressOnTheIslandSaysWhatWouldComeOut() throws {
            let rig = PieceControllerTests.Rig()
            defer { rig.close() }
            rig.music()
            let host = IslandHostView(controller: rig.island, actions: IslandActions(), artwork: ArtworkProvider())
            let pointer = OffscreenPointer(host, hosting: host, size: rig.island.canvasSize)
            defer { pointer.close() }
            var pressed: [(ActivityID, IslandEvent?)] = []
            host.onPress = { pressed.append(($0, $1)) }
            rig.island.onGeometryTarget = { [weak host] in host?.setTarget($0) }
            let wing = NSPoint(x: host.bounds.midX - 100, y: host.bounds.maxY - 12)
            host.mouseLocation = { [panel = pointer.panel] in panel.convertPoint(toScreen: wing) }
            host.mouseDown(with: try event(.leftMouseDown, wing, in: pointer.panel))
            #expect(pressed.map(\.0) == ["nowplaying"] && pressed.first?.1 == .clicked)
            #expect(rig.island.model.isExpanded, "The click is as fast as it was")
            host.mouseDown(with: try event(.leftMouseDown, NSPoint(x: host.bounds.midX, y: host.bounds.maxY - 40), in: pointer.panel))
            #expect(pressed.count == 2 && pressed.last?.1 == nil)
        }
    }
}
