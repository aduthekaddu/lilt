import AppKit
import Testing
@testable import Lilt
import LiltCore

@MainActor
@Suite("Holding a key to reach what is under the island", .serialized)
struct StepAsideTests {
    private func rig(_ key: StepAsideKey, held: NSEvent.ModifierFlags) throws -> PointerRig {
        let rig = try PointerRig()
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: false))
        rig.controller.send(.setBehavior(IslandBehavior(haptics: false, stepAside: key)))
        rig.host.behaviorChanged()
        rig.host.heldKeys = { held }
        return rig
    }

    private func moveOn(_ rig: PointerRig) {
        rig.jump(to: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        rig.moveSlowly(for: 0.6, speed: 5)
    }

    @Test(arguments: [(StepAsideKey.option, NSEvent.ModifierFlags.option), (.control, .control), (.command, .command)])
    func theIslandGivesWayUntilTheKeyIsUp(key: StepAsideKey, flag: NSEvent.ModifierFlags) throws {
        let rig = try rig(key, held: [flag, .capsLock])
        defer { rig.close() }
        moveOn(rig)
        #expect(rig.controller.state.presentation == .hidden)
        #expect(!rig.controller.model.isExpanded)
        rig.host.lookAtStepAsideKey()
        #expect(rig.controller.state.presentation == .hidden, "the key is still down")
        rig.host.heldKeys = { [] }
        rig.host.lookAtStepAsideKey()
        #expect(rig.controller.state.presentation.kind == .compact)
        #expect(!rig.controller.model.isExpanded, "the pointer has not rested on it since")
    }

    /// Thrown onto the island, the pointer is reported there once and then lies still.
    @Test(arguments: [true, false])
    func itGivesWayToAPointerThatIsReportedOnce(asEntry: Bool) async throws {
        let rig = try rig(.option, held: .option)
        defer { rig.close() }
        let place = NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY)
        asEntry ? rig.cross(to: place) : rig.jump(to: place)
        #expect(rig.controller.state.presentation == .hidden)
        try await Task.sleep(for: .seconds(0.5))
        #expect(!rig.controller.model.isExpanded)
    }

    @Test func anotherKeyOrNoneChosenOpensItAsAlways() throws {
        for (key, held) in [(StepAsideKey.option, NSEvent.ModifierFlags.command), (.none, .option), (.option, [])] {
            let rig = try rig(key, held: held)
            defer { rig.close() }
            moveOn(rig)
            #expect(rig.controller.model.isExpanded)
        }
    }

    @Test func aClickWithTheKeyDoesNotOpenIt() throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        rig.jump(to: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        rig.host.heldKeys = { .option }
        rig.press()
        #expect(rig.controller.state.presentation == .hidden)
    }

    /// The pointer lies still on the island when the key goes down. The click that follows is for what is under it.
    @Test func aKeyPressedUnderAStillPointerCounts() throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(expandOnHover: false, haptics: false, stepAside: .option)))
        rig.host.behaviorChanged()
        moveOn(rig)
        #expect(rig.host.isWatchingKey)
        rig.host.heldKeys = { .option }
        rig.host.lookForKey(at: ProcessInfo.processInfo.systemUptime)
        #expect(rig.controller.state.presentation == .hidden)
        #expect(!rig.host.isWatchingKey)
    }

    /// The key goes down a moment before the island would open, between two looks at it.
    @Test func aKeyPressedJustBeforeItOpensCounts() async throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(hoverDelay: 0.05, haptics: false, stepAside: .option)))
        rig.host.behaviorChanged()
        rig.jump(to: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        #expect(rig.host.pendingWorkCount == 1)
        rig.host.heldKeys = { .option }
        #expect(await until { rig.host.pendingWorkCount == 0 })
        #expect(!rig.controller.model.isExpanded)
        #expect(rig.controller.state.presentation == .hidden)
        rig.host.heldKeys = { [] }
        rig.host.lookAtStepAsideKey()
        try await Task.sleep(for: .seconds(0.1))
        #expect(rig.controller.state.presentation.kind == .compact, "the pointer has not rested on it since")
    }

    /// The key is up again before the pointer has rested long enough. That rest was not for the island.
    @Test func aKeyHeldForAMomentTakesTheRestBack() async throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(hoverDelay: 0.2, haptics: false, stepAside: .option)))
        rig.host.behaviorChanged()
        rig.jump(to: NSPoint(x: rig.host.bounds.midX, y: rig.host.islandRect.midY))
        rig.host.heldKeys = { .option }
        rig.host.lookForKey(at: ProcessInfo.processInfo.systemUptime)
        #expect(rig.controller.state.presentation == .hidden)
        rig.host.heldKeys = { [] }
        rig.host.lookAtStepAsideKey()
        #expect(rig.host.pendingWorkCount == 0)
        try await Task.sleep(for: .seconds(0.4))
        #expect(rig.controller.state.presentation.kind == .compact)
        rig.moveSlowly(for: 0.3, speed: 5)
        #expect(rig.controller.model.isExpanded, "it moved and rested")
    }

    /// A pointer that was left on the island for an hour does not wake the Mac.
    @Test func theKeyIsNotWatchedForLongNorWithoutTheSetting() throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        rig.controller.send(.setBehavior(IslandBehavior(expandOnHover: false, haptics: false, stepAside: .option)))
        rig.host.behaviorChanged()
        moveOn(rig)
        rig.host.lookForKey(at: ProcessInfo.processInfo.systemUptime + 60)
        #expect(!rig.host.isWatchingKey)
        rig.controller.send(.setBehavior(IslandBehavior(expandOnHover: false, haptics: false)))
        rig.host.behaviorChanged()
        moveOn(rig)
        #expect(!rig.host.isWatchingKey)
    }

    /// Thrown against the top edge, the pointer comes down a little and rests: from then on the usual delay counts.
    @Test func aPointerThatComesDownFromTheEdgeWaitsNoLongerThanUsual() throws {
        let rig = try PointerRig()
        defer { rig.close() }
        rig.controller.send(.upsert(PointerRig.activity(actions: []), alert: false))
        rig.controller.send(.setBehavior(IslandBehavior(hoverDelay: 5, haptics: false, guardsTopEdge: true)))
        rig.host.behaviorChanged()
        let x = rig.host.bounds.midX
        rig.jump(to: NSPoint(x: x, y: rig.host.bounds.maxY - 1))
        rig.moveSlowly(for: 0.05, speed: 5)
        let guarded = rig.host.restCheckTime
        rig.jump(to: NSPoint(x: x, y: rig.host.bounds.maxY - 6))
        rig.moveSlowly(for: 0.02, speed: 5)
        #expect(guarded.isFinite)
        #expect(rig.host.restCheckTime < guarded - 0.2)
    }

    @Test func anOpenIslandStaysWhileItsButtonsAreOptionClicked() throws {
        let rig = try rig(.option, held: [])
        defer { rig.close() }
        moveOn(rig)
        #expect(rig.controller.model.isExpanded)
        rig.host.heldKeys = { .option }
        rig.press()
        #expect(rig.controller.state.presentation != .hidden)
    }

    /// The setting is changed while the island is away.
    @Test func turningItOffBringsTheIslandBack() throws {
        let rig = try rig(.option, held: .option)
        defer { rig.close() }
        moveOn(rig)
        rig.controller.send(.setBehavior(IslandBehavior(haptics: false)))
        rig.host.lookAtStepAsideKey()
        #expect(rig.controller.state.presentation.kind == .compact)
    }
}
