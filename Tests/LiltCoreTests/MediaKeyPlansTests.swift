import Testing
@testable import LiltCore

@Suite("Media key decisions")
struct MediaKeyDecisionTests {
    private func down(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true) }
    private func held(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true, isRepeat: true) }
    private func up(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: false) }

    // MARK: Decisions

    @Test func successConsumes() {
        var decider = MediaKeyDecider()
        var applied: [MediaKey] = []
        let apply: (MediaKey, Int) -> String? = { key, _ in applied.append(key); return "hud" }
        #expect(decider.handle(down(.soundUp), modifiers: [], eligible: true, apply: apply) == .consumed("hud"))
        #expect(decider.handle(held(.soundUp), modifiers: [], eligible: true, apply: apply) == .consumed("hud"))
        // A key up changes nothing and shows nothing.
        #expect(decider.handle(up(.soundUp), modifiers: [], eligible: true, apply: apply) == .consumed(nil))
        #expect(applied == [.soundUp, .soundUp])
    }

    @Test func anyFailureReturnsTheEvent() {
        var decider = MediaKeyDecider()
        var calls = 0
        let failing: (MediaKey, Int) -> String? = { _, _ in calls += 1; return nil }
        #expect(decider.handle(down(.mute), modifiers: [], eligible: true, apply: failing) == .passed)
        // The rest of the press is macOS's: its repeats and key up pass without another try.
        #expect(decider.handle(held(.mute), modifiers: [], eligible: true, apply: failing) == .passed)
        #expect(decider.handle(up(.mute), modifiers: [], eligible: true, apply: failing) == .passed)
        #expect(calls == 1)
        // The next press is Lilt's to try again.
        #expect(decider.handle(down(.mute), modifiers: [], eligible: true) { _, _ in "hud" } == .consumed("hud"))
    }

    @Test func aFailedRepeatPassesItsRest() {
        var decider = MediaKeyDecider()
        var results = ["hud", nil, "hud"]
        let apply: (MediaKey, Int) -> String? = { _, _ in results.removeFirst() }
        #expect(decider.handle(down(.soundDown), modifiers: [], eligible: true, apply: apply) == .consumed("hud"))
        #expect(decider.handle(held(.soundDown), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(decider.handle(held(.soundDown), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(decider.handle(up(.soundDown), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(results == ["hud"])
    }

    @Test func eligibilityIsReadAtTheKey() {
        var decider = MediaKeyDecider()
        var calls = 0
        let apply: (MediaKey, Int) -> String? = { _, _ in calls += 1; return "hud" }
        // The island is open at this key: macOS gets it, and Lilt changes nothing.
        #expect(decider.handle(down(.brightnessUp), modifiers: [], eligible: false, apply: apply) == .passed)
        #expect(decider.handle(up(.brightnessUp), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(calls == 0)
        // Closed again by the next key.
        #expect(decider.handle(down(.brightnessUp), modifiers: [], eligible: true, apply: apply) == .consumed("hud"))
        #expect(calls == 1)
    }

    @Test func takenThenIneligiblePassesItsRest() {
        var decider = MediaKeyDecider()
        var calls = 0
        let apply: (MediaKey, Int) -> String? = { _, _ in calls += 1; return "hud" }
        #expect(decider.handle(down(.soundUp), modifiers: [], eligible: true, apply: apply) == .consumed("hud"))
        // The island opened under the held key.
        #expect(decider.handle(held(.soundUp), modifiers: [], eligible: false, apply: apply) == .passed)
        #expect(decider.handle(held(.soundUp), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(decider.handle(up(.soundUp), modifiers: [], eligible: true, apply: apply) == .passed)
        #expect(calls == 1)
    }

    @Test func shortcutsPassWithoutApplying() {
        var decider = MediaKeyDecider()
        for modifiers: MediaKeyModifiers in [[.control], [.command], [.option]] {
            let outcome = decider.handle(down(.brightnessDown), modifiers: modifiers, eligible: true) { _, _ -> String? in
                Issue.record("a shortcut must not be applied")
                return "hud"
            }
            #expect(outcome == .passed)
        }
    }

    @Test func stepsReachTheApply() {
        var decider = MediaKeyDecider()
        var seen: [Int] = []
        _ = decider.handle(down(.soundUp), modifiers: [.shift, .option], eligible: true) { _, steps in seen.append(steps); return "hud" }
        _ = decider.handle(down(.soundDown), modifiers: [.shift], eligible: true) { _, steps in seen.append(steps); return "hud" }
        #expect(seen == [64, 16])
    }

    /// The case that broke the queued design: at 100 %, a Down whose read fails, then an Up.
    /// Each key is answered in its place in the stream, so whoever handles it, macOS applies the
    /// Down before Lilt applies the Up, and the level ends at 100 %.
    @Test func fullVolumeDownThenUpKeepsOrder() {
        var decider = MediaKeyDecider()
        var level = 1.0
        var stream: [String] = []
        let events: [(MediaKeyPress, Bool)] = [(down(.soundDown), false), (up(.soundDown), true),
                                               (down(.soundUp), true), (up(.soundUp), true)]
        for (press, works) in events {
            let outcome = decider.handle(press, modifiers: [], eligible: true) { key, steps -> Double? in
                guard works else { return nil }
                level = LevelStep.next(from: level, key.direction!, steps: steps)
                return level
            }
            if outcome.isConsumed {
                stream.append("lilt")
            } else {
                // macOS handles this very event now, before the tap sees the next one.
                if press.isDown, let direction = press.key.direction { level = LevelStep.next(from: level, direction, steps: 16) }
                stream.append("macOS")
            }
        }
        #expect(stream == ["macOS", "macOS", "lilt", "lilt"])
        #expect(level == 1)
    }

    @Test func outcomeKnowsWhetherItConsumed() {
        #expect(MediaKeyOutcome<Int>.consumed(nil).isConsumed)
        #expect(MediaKeyOutcome<Int>.consumed(1).isConsumed)
        #expect(!MediaKeyOutcome<Int>.passed.isConsumed)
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
