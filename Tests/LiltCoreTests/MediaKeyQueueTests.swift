import Testing
@testable import LiltCore

@Suite("Media key queue")
struct MediaKeyQueueTests {
    private func down(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true) }
    private func held(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true, isRepeat: true) }
    private func up(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: false) }
    private let always: (MediaKey) -> Bool = { _ in true }

    /// What the worker would do with every queued event, given what each apply returns.
    private func drain(_ queue: inout MediaKeyQueue, applies: (MediaKeyQueue.Entry) -> Bool = { _ in true },
                       eligible: (MediaKey) -> Bool = { _ in true }, now: Double = 0) -> [String] {
        var log: [String] = []
        while let step = queue.next(eligible: eligible, now: now) {
            switch step {
            case .drop(let entry): log.append("drop \(entry.id)")
            case .repost(let entry): log.append("repost \(entry.id)")
            case .apply(let entry):
                if applies(entry) {
                    log.append("apply \(entry.id)")
                    #expect(queue.resolve(applied: true, now: now) == nil)
                } else if case .repost(let back) = queue.resolve(applied: false, now: now) {
                    log.append("repost \(back.id)")
                }
            }
        }
        return log
    }

    @Test func idleQueuePassesUntakenKeys() {
        var queue = MediaKeyQueue()
        #expect(queue.admit(down(.soundUp), modifiers: [], eligible: false, now: 0) == nil)
        #expect(queue.admit(down(.brightnessUp), modifiers: [.control], eligible: true, now: 0) == nil)
        #expect(queue.isEmpty)
    }

    @Test func takenPressesApplyInOrder() {
        var queue = MediaKeyQueue()
        #expect(queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0) == 1)
        #expect(queue.admit(held(.soundUp), modifiers: [], eligible: true, now: 0) == 2)
        #expect(queue.admit(up(.soundUp), modifiers: [], eligible: true, now: 0) == 3)
        #expect(drain(&queue) == ["apply 1", "apply 2", "drop 3"])
        #expect(queue.isEmpty && !queue.isFallingBack)
    }

    @Test func stepsTravelWithTheEntry() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [.shift, .option], eligible: true, now: 0)
        #expect(queue.next(eligible: always, now: 0) == .apply(.init(id: 1, press: down(.soundUp), route: .apply(press: 1, steps: 64))))
    }

    /// The reviewer's case: at 100 %, a Down whose read fails, then an Up (a stretch).
    @Test func fullVolumeDownThenUpKeepsOrder() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundDown), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(up(.soundDown), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(up(.soundUp), modifiers: [], eligible: true, now: 0)
        let log = drain(&queue, applies: { $0.press.key != .soundDown })
        // The failed Down goes to the system, so the Up behind it must too.
        #expect(log == ["repost 1", "repost 2", "repost 3", "repost 4"])
        // macOS handles them in order: down to 15/16, back up to 1. Lilt applying the Up first
        // and the system the Down later would have ended at 15/16.
        var level = 1.0
        for press in [down(.soundDown), down(.soundUp)] {
            level = LevelStep.next(from: level, press.key.direction!, steps: 16)
        }
        #expect(level == 1)
    }

    @Test func fallbackCoversEverythingQueuedAfter() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(down(.brightnessUp), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(down(.mute), modifiers: [], eligible: true, now: 0)
        #expect(drain(&queue, applies: { $0.press.key != .brightnessUp }) == ["apply 1", "repost 2", "repost 3"])
    }

    @Test func eligibilityIsCheckedAgainAtApply() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(down(.soundDown), modifiers: [], eligible: true, now: 0)
        // The island opened before the worker got to them.
        #expect(drain(&queue, eligible: { _ in false }) == ["repost 1", "repost 2"])
        var later = MediaKeyQueue()
        _ = later.admit(down(.brightnessUp), modifiers: [], eligible: true, now: 0)
        _ = later.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        #expect(drain(&later, eligible: { $0 != .brightnessUp }) == ["repost 1", "repost 2"])
    }

    @Test func passedKeysWaitBehindQueuedOnes() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        // Lilt would leave this one alone, but passing it now would put it ahead of the Up.
        #expect(queue.admit(down(.soundDown), modifiers: [], eligible: false, now: 0) == 2)
        #expect(drain(&queue) == ["apply 1", "repost 2"])
    }

    @Test func aKeyArrivingMidApplyWaits() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        guard case .apply = queue.next(eligible: always, now: 0) else { Issue.record("expected apply"); return }
        #expect(queue.next(eligible: always, now: 0) == nil)
        #expect(queue.admit(down(.brightnessUp), modifiers: [.command], eligible: true, now: 0) == 2)
        #expect(queue.resolve(applied: true, now: 0) == nil)
        #expect(drain(&queue) == ["repost 2"])
    }

    @Test func fallbackLastsUntilRepostsReturn() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        #expect(drain(&queue, applies: { _ in false }, now: 0) == ["repost 1"])
        // The queue is empty, but macOS does not have the re-posted Up yet.
        #expect(queue.admit(down(.soundDown), modifiers: [], eligible: true, now: 0.1) == 2)
        #expect(drain(&queue, now: 0.1) == ["repost 2"])
        queue.returned(now: 0.2)
        queue.returned(now: 0.2)
        #expect(!queue.isFallingBack)
        #expect(queue.admit(down(.soundDown), modifiers: [], eligible: true, now: 0.3) == 3)
        #expect(drain(&queue, now: 0.3) == ["apply 3"])
    }

    @Test func fallbackEndsAfterTheReturnWindow() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = drain(&queue, applies: { _ in false }, now: 0)
        // The re-post never came back through the tap (it was disabled meanwhile).
        #expect(queue.admit(down(.soundUp), modifiers: [], eligible: false, now: 0.4) == 2)
        _ = drain(&queue, now: 0.4)
        #expect(queue.admit(down(.soundUp), modifiers: [], eligible: false, now: 0.4 + MediaKeyQueue.returnWindow + 0.01) == nil)
    }

    @Test func aRepostedPressPassesItsRest() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = drain(&queue, applies: { _ in false }, now: 0)
        queue.returned(now: 0.01)
        // The press is the system's now: its repeats and key up pass straight through.
        #expect(queue.admit(held(.soundUp), modifiers: [], eligible: true, now: 0.02) == nil)
        #expect(queue.admit(up(.soundUp), modifiers: [], eligible: true, now: 0.02) == nil)
    }

    @Test func stoppingHandsTheQueueToTheSystem() {
        var queue = MediaKeyQueue()
        _ = queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0)
        _ = queue.admit(up(.soundUp), modifiers: [], eligible: true, now: 0)
        queue.fallBack()
        #expect(drain(&queue) == ["repost 1", "repost 2"])
    }

    @Test func aFullQueuePassesKeys() {
        var queue = MediaKeyQueue()
        for _ in 0..<MediaKeyQueue.capacity {
            #expect(queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0) != nil)
        }
        #expect(queue.admit(down(.soundUp), modifiers: [], eligible: true, now: 0) == nil)
    }

    // MARK: Writes

    @Test func allWritesSucceed() {
        var written: [LevelWrite.Control: Double] = [:]
        let writes = [LevelWrite(.volume(element: 1), from: 0.25, to: 0.3125), LevelWrite(.volume(element: 2), from: 0.75, to: 0.8125)]
        #expect(AllOrNothing.perform(writes) { control, value in written[control] = value; return true })
        #expect(written == [.volume(element: 1): 0.3125, .volume(element: 2): 0.8125])
        #expect(AllOrNothing.perform([]) { _, _ in Issue.record("no write expected"); return false })
    }

    @Test func aFailedWriteUndoesTheOthers() {
        var log: [String] = []
        let writes = [LevelWrite(.volume(element: 1), from: 0.25, to: 0.3125), LevelWrite(.volume(element: 2), from: 0.75, to: 0.8125),
                      LevelWrite(.mute, from: 1, to: 0)]
        let ok = AllOrNothing.perform(writes) { control, value in
            log.append("\(control) \(value)")
            return control != .volume(element: 2)
        }
        #expect(!ok)
        #expect(log == ["volume(element: 1) 0.3125", "volume(element: 2) 0.8125", "volume(element: 1) 0.25"])
    }

    @Test func unmuteThenLevelFailureRestoresMute() {
        var log: [String] = []
        let writes = [LevelWrite(.mute, from: 1, to: 0), LevelWrite(.volume(element: 0), from: 0.5, to: 0.5625)]
        // The undo of the mute fails too; the press still counts as not applied.
        let ok = AllOrNothing.perform(writes) { control, value in
            log.append("\(control) \(value)")
            return control == .mute && value == 0
        }
        #expect(!ok)
        #expect(log == ["mute 0.0", "volume(element: 0) 0.5625", "mute 1.0"])
    }

    // MARK: Plans

    @Test func muteNeedsOnlyAMute() {
        let plan = KeyPlan.volume(.mute, readings: [], mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.mute, from: 0, to: 1)], level: 0, isMuted: true))
        #expect(KeyPlan.volume(.mute, readings: [], mute: .unreadable, muteSettable: true, steps: 16) == nil)
        #expect(KeyPlan.volume(.mute, readings: [], mute: .known(true), muteSettable: false, steps: 16) == nil)
    }

    @Test func anUnreadableMuteIsNeverGuessed() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        // The output may be muted: stepping without unmuting, or toggling blind, would differ from macOS.
        for key in [MediaKey.soundUp, .soundDown, .mute] {
            #expect(KeyPlan.volume(key, readings: master, mute: .unreadable, muteSettable: true, steps: 16) == nil)
        }
        // An output with no mute at all steps as unmuted.
        #expect(KeyPlan.volume(.soundUp, readings: master, mute: .unsupported, muteSettable: false, steps: 16)
            == KeyPlan(writes: [LevelWrite(.volume(element: 0), from: 0.5, to: 0.5625)], level: 0.5625))
        #expect(KeyPlan.volume(.mute, readings: master, mute: .unsupported, muteSettable: false, steps: 16) == nil)
    }

    @Test func steppingMutedUnmutesInTheSamePlan() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        let plan = KeyPlan.volume(.soundUp, readings: master, mute: .known(true), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.volume(element: 0), from: 0.5, to: 0.5625), LevelWrite(.mute, from: 1, to: 0)],
                                level: 0.5625, isMuted: false))
    }

    @Test func channelPlansKeepBalance() {
        let stereo = [ChannelReading(element: 1, level: 0.25), ChannelReading(element: 2, level: 0.75)]
        let plan = KeyPlan.volume(.soundUp, readings: stereo, mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.volume(element: 1), from: 0.25, to: 0.3125), LevelWrite(.volume(element: 2), from: 0.75, to: 0.8125)])
        #expect(plan?.level == 0.8125)
    }

    @Test func unusablePlansGoToTheSystem() {
        // No readable, settable volume.
        #expect(KeyPlan.volume(.soundUp, readings: [], mute: .known(false), muteSettable: true, steps: 16) == nil)
        // Muted at the limit with a mute Lilt cannot clear: nothing to do, no stretch.
        let full = [ChannelReading(element: 0, level: 1)]
        #expect(KeyPlan.volume(.soundUp, readings: full, mute: .known(true), muteSettable: false, steps: 16) == nil)
        #expect(KeyPlan.brightness(.brightnessUp, level: nil, steps: 16) == nil)
        #expect(KeyPlan.brightness(.soundUp, level: 0.5, steps: 16) == nil)
    }

    @Test func limitPlansStretchWithoutWrites() {
        let full = [ChannelReading(element: 0, level: 1)]
        #expect(KeyPlan.volume(.soundUp, readings: full, mute: .known(false), muteSettable: true, steps: 16)
            == KeyPlan(writes: [], level: 1, stretch: .up))
        #expect(KeyPlan.brightness(.brightnessDown, level: 0, steps: 16) == KeyPlan(writes: [], level: 0, stretch: .down))
        #expect(KeyPlan.brightness(.brightnessUp, level: 0.5, steps: 16)
            == KeyPlan(writes: [LevelWrite(.brightness, from: 0.5, to: 0.5625)], level: 0.5625))
    }
}
