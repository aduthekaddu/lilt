import Testing
@testable import LiltCore

@Suite("Media key plans")
struct MediaKeyPlansTests {
    // MARK: Write outcomes

    @Test func everyWriteAcceptedIsApplied() {
        var written: [LevelWrite.Control: Double] = [:]
        let writes = [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125)]
        #expect(WriteOutcome.perform(writes) { control, value in written[control] = value; return true } == .applied)
        #expect(written == [.volume(element: 1): 0.3125, .volume(element: 2): 0.8125])
        // A stretch at the limit writes nothing and is applied.
        #expect(WriteOutcome.perform([]) { _, _ in Issue.record("no write expected"); return false } == .applied)
    }

    @Test func aRefusedFirstWriteIsUnchanged() {
        var calls = 0
        let writes = [LevelWrite(.brightness, to: 0.5), LevelWrite(.brightness, to: 0.6)]
        #expect(WriteOutcome.perform(writes) { _, _ in calls += 1; return false } == .unchanged)
        #expect(calls == 1)
    }

    @Test func aRefusalAfterAnAcceptedWriteIsUncertain() {
        var log: [String] = []
        let writes = [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125),
                      LevelWrite(.volume(element: 3), to: 0.5)]
        let outcome = WriteOutcome.perform(writes) { control, value in
            log.append("\(control) \(value)")
            return control != .volume(element: 2)
        }
        #expect(outcome == .uncertain)
        // Nothing is written back: no undo, and nothing after the refusal.
        #expect(log == ["volume(element: 1) 0.3125", "volume(element: 2) 0.8125"])
    }

    @Test func aMutedStepRefusedAfterTheUnmuteIsUncertain() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        let plan = KeyPlan.volume(.soundUp, readings: master, mute: .known(true), muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.5625)])
        let outcome = WriteOutcome.perform(plan?.writes ?? []) { control, _ in control == .mute }
        #expect(outcome == .uncertain)
        // The unmute itself refused: nothing was submitted.
        #expect(WriteOutcome.perform(plan?.writes ?? []) { _, _ in false } == .unchanged)
    }

    // MARK: Plans

    @Test func muteNeedsOnlyAMute() {
        let plan = KeyPlan.volume(.mute, readings: [], mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.mute, to: 1)], levels: [], isMuted: true))
        #expect(KeyPlan.volume(.mute, readings: [], mute: .unreadable, muteSettable: true, steps: 16) == nil)
        #expect(KeyPlan.volume(.mute, readings: [], mute: .known(true), muteSettable: false, steps: 16) == nil)
    }

    @Test func anUnreadableMuteIsNeverGuessed() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        for key in [MediaKey.soundUp, .soundDown, .mute] {
            #expect(KeyPlan.volume(key, readings: master, mute: .unreadable, muteSettable: true, steps: 16) == nil)
        }
        // An output with no mute at all steps as unmuted.
        #expect(KeyPlan.volume(.soundUp, readings: master, mute: .unsupported, muteSettable: false, steps: 16)
            == KeyPlan(writes: [LevelWrite(.volume(element: 0), to: 0.5625)], levels: [0.5625]))
        #expect(KeyPlan.volume(.mute, readings: master, mute: .unsupported, muteSettable: false, steps: 16) == nil)
    }

    @Test func steppingMutedUnmutesInTheSamePlan() {
        let master = [ChannelReading(element: 0, level: 0.5)]
        let plan = KeyPlan.volume(.soundUp, readings: master, mute: .known(true), muteSettable: true, steps: 16)
        #expect(plan == KeyPlan(writes: [LevelWrite(.mute, to: 0), LevelWrite(.volume(element: 0), to: 0.5625)],
                                levels: [0.5625], isMuted: false))
    }

    @Test func channelPlansKeepBalance() {
        let stereo = [ChannelReading(element: 1, level: 0.25), ChannelReading(element: 2, level: 0.75)]
        let plan = KeyPlan.volume(.soundUp, readings: stereo, mute: .known(false), muteSettable: true, steps: 16)
        #expect(plan?.writes == [LevelWrite(.volume(element: 1), to: 0.3125), LevelWrite(.volume(element: 2), to: 0.8125)])
        #expect(plan?.levels == [0.3125, 0.8125])
        #expect(plan?.level == 0.8125)
    }

    @Test func unusablePlansGoToTheSystem() {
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
            == KeyPlan(writes: [], levels: [1], stretch: .up))
        #expect(KeyPlan.brightness(.brightnessDown, level: 0, steps: 16) == KeyPlan(writes: [], levels: [0], stretch: .down))
        #expect(KeyPlan.brightness(.brightnessUp, level: 0.5, steps: 16)
            == KeyPlan(writes: [LevelWrite(.brightness, to: 0.5625)], levels: [0.5625]))
    }

    // MARK: Pending intent

    /// How a device reports a level after writes: the latest, a write or two behind, or halfway
    /// between the last two (a brightness ramp).
    private enum Lag { case none, writes(Int), ramping }

    /// Presses `keys` 50 ms apart on a device that starts at `start` and reports as `lag` says,
    /// planning from the intent each time as `LevelKeys` does. Returns the level after each press.
    private func burst(_ keys: [MediaKey], from start: [Double], lag: Lag, steps: Int = 16) -> [[Double]] {
        var intent = PendingIntent()
        var device = [start]
        var levels: [[Double]] = []
        for (index, key) in keys.enumerated() {
            let now = 10 + Double(index) * 0.05
            let reading: [Double]
            switch lag {
            case .none: reading = device[device.count - 1]
            case .writes(let behind): reading = device[max(0, device.count - 1 - behind)]
            case .ramping:
                let last = device[device.count - 1], before = device[max(0, device.count - 2)]
                reading = zip(last, before).map { ($0 + $1) / 2 }
            }
            let basis = intent.basis(levels: reading, mute: .unsupported, now: now).levels
            let next = LevelStep.next(channels: basis, key.direction!, steps: steps)
            intent.wrote(from: basis, to: next, muted: nil, now: now)
            device.append(next)
            levels.append(next)
        }
        return levels
    }

    @Test func aBurstOfUpsNeverLosesAStep() {
        let ups = [MediaKey](repeating: .soundUp, count: 5)
        let expected = [9.0, 10, 11, 12, 13].map { [$0 / 16] }
        for lag in [Lag.none, .writes(1), .writes(2), .ramping] {
            #expect(burst(ups, from: [0.5], lag: lag) == expected)
        }
        let three = burst([.brightnessUp, .brightnessUp, .brightnessUp], from: [0.25], lag: .writes(2))
        #expect(three == [[5.0 / 16], [6.0 / 16], [7.0 / 16]])
    }

    @Test func mixedUpsAndDownsNeverMoveBackward() {
        let keys: [MediaKey] = [.soundUp, .soundUp, .soundDown, .soundUp, .soundDown, .soundDown, .soundUp]
        let expected = [9.0, 10, 9, 10, 9, 8, 9].map { [$0 / 16] }
        for lag in [Lag.none, .writes(1), .writes(2), .ramping] {
            #expect(burst(keys, from: [0.5], lag: lag) == expected)
        }
    }

    @Test func fineStepsSurviveLagToo() {
        let keys = [MediaKey](repeating: .soundDown, count: 4)
        #expect(burst(keys, from: [0.5], lag: .writes(2), steps: 64) == [31.0, 30, 29, 28].map { [$0 / 64] })
    }

    @Test func channelsKeepTheirBalanceThroughLag() {
        let levels = burst([.soundUp, .soundUp, .soundUp], from: [0.25, 0.75], lag: .writes(1))
        #expect(levels == [[0.3125, 0.8125], [0.375, 0.875], [0.4375, 0.9375]])
    }

    @Test func aReadingOutsideTheSpanIsExternal() {
        var intent = PendingIntent()
        intent.wrote(from: [0.5], to: [0.5625], muted: nil, now: 10)
        intent.wrote(from: [0.5625], to: [0.625], muted: nil, now: 10.05)
        // A slider moved it to 0.2: plan from there, and the intent restarts.
        #expect(intent.basis(levels: [0.2], mute: .unsupported, now: 10.1).levels == [0.2])
        #expect(intent.isEmpty)
        // Above the span is external too; inside (with the tolerance) is an older observation.
        intent.wrote(from: [0.5], to: [0.5625], muted: nil, now: 20)
        #expect(intent.basis(levels: [0.5 - PendingIntent.tolerance / 2], mute: .unsupported, now: 20.1).levels == [0.5625])
        #expect(intent.basis(levels: [0.7], mute: .unsupported, now: 20.2).levels == [0.7])
    }

    @Test func theIntentExpiresAfterASecond() {
        var intent = PendingIntent()
        intent.wrote(from: [0.5], to: [0.5625], muted: nil, now: 10)
        #expect(intent.basis(levels: [0.5], mute: .unsupported, now: 10.9).levels == [0.5625])
        #expect(intent.basis(levels: [0.5], mute: .unsupported, now: 11.1).levels == [0.5])
        #expect(intent.isEmpty)
    }

    @Test func aChannelCountChangeIsExternal() {
        var intent = PendingIntent()
        intent.wrote(from: [0.5], to: [0.5625], muted: nil, now: 10)
        #expect(intent.basis(levels: [0.5, 0.5], mute: .unsupported, now: 10.1).levels == [0.5, 0.5])
    }

    @Test func muteTogglesWithinTheWindowAlternate() {
        var intent = PendingIntent()
        var device = [false]
        var states: [Bool] = []
        for index in 0..<5 {
            let now = 10 + Double(index) * 0.05
            // The device reports a toggle two presses late.
            let reading = device[max(0, device.count - 3)]
            let basis = intent.basis(levels: [0.5], mute: .known(reading), now: now)
            guard let plan = KeyPlan.volume(.mute, readings: [ChannelReading(element: 0, level: basis.levels[0])],
                                            mute: basis.mute, muteSettable: true, steps: 16) else {
                Issue.record("mute must plan")
                return
            }
            intent.wrote(from: basis.levels, to: plan.levels, muted: plan.isMuted, now: now)
            device.append(plan.isMuted)
            states.append(plan.isMuted)
        }
        #expect(states == [true, false, true, false, true])
    }

    @Test func anUnreadableMuteStaysUnreadWithinTheWindow() {
        var intent = PendingIntent()
        intent.wrote(from: [0.5], to: [0.5], muted: true, now: 10)
        #expect(intent.basis(levels: [0.5], mute: .unreadable, now: 10.1).mute == .unreadable)
        #expect(intent.basis(levels: [0.5], mute: .known(false), now: 10.2).mute == .known(true))
    }

    @Test func clearingForgetsTheIntent() {
        var intent = PendingIntent()
        intent.wrote(from: [0.5], to: [0.5625], muted: nil, now: 10)
        intent.clear()
        #expect(intent.basis(levels: [0.5], mute: .unsupported, now: 10.1).levels == [0.5])
    }
}
