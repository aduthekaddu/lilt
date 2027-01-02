import Testing
@testable import LiltCore

@Suite("Key ownership")
struct KeyOwnershipTests {
    private func down(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true) }
    private func held(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true, isRepeat: true) }
    private func up(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: false) }

    private static let speakers = MediaKeySnapshot.Output(device: 40, name: "Speakers", elements: [0], hasMute: true, muteSettable: true)

    /// Everything allowed, as main would report it.
    private func snapshot(visible: Bool = true, output: MediaKeySnapshot.Output? = speakers,
                          display: UInt32? = 1, keyboard: UInt64? = 1) -> MediaKeySnapshot {
        var snapshot = MediaKeySnapshot(hudVisible: visible, brightnessDisplay: display, keyboardBrightnessID: keyboard)
        snapshot.setOutput(output, now: 0)
        return snapshot
    }

    /// A session that started at 0 and saw the snapshot's output generation.
    private func decider(_ snapshot: MediaKeySnapshot) -> MediaKeyDecider {
        MediaKeyDecider(now: 0, outputGeneration: snapshot.outputGeneration)
    }

    private func applied(_ change: String = "hud", duration: Double = 0) -> (MediaKey, Int) -> KeyTransaction<String> {
        { _, _ in KeyTransaction(.applied(change), duration: duration) }
    }

    private let refused: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in KeyTransaction(.unchanged) }

    private let never: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in
        Issue.record("a key macOS owns must not be applied")
        return KeyTransaction(.unchanged)
    }

    // MARK: Taking a press

    @Test func aSessionStartsAsMacOSForASecond() {
        let snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 0.5, apply: never) == .passed)
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snap, now: 0.6, apply: never) == .passed)
        // The pass restarted the output's quiet second; brightness was quiet since the start.
        #expect(keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 1.2, apply: applied()) == .consumed("hud"))
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 1.2, apply: never) == .passed)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2.4, apply: applied()) == .consumed("hud"))
    }

    @Test func aTakenPressIsTakenWhole() {
        let snap = snapshot()
        var keys = decider(snap)
        var calls = 0
        let apply: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in calls += 1; return KeyTransaction(.applied("hud")) }
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: apply) == .consumed("hud"))
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.1, apply: apply) == .consumed("hud"))
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snap, now: 2.2, apply: apply) == .consumed(nil))
        #expect(calls == 2)
        // A stray key up after the press is over belongs to macOS.
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snap, now: 2.3, apply: never) == .passed)
    }

    @Test func everyPassedEventRestartsTheQuietSecond() {
        let snap = snapshot()
        var keys = decider(snap)
        // A system shortcut is macOS's, and so is its control for a second after.
        #expect(keys.handle(down(.brightnessDown), modifiers: [.control], snapshot: snap, now: 5, apply: never) == .passed)
        #expect(keys.handle(down(.brightnessDown), modifiers: [], snapshot: snap, now: 5.5, apply: never) == .passed)
        // The repeat of a press that started with macOS stays with macOS and restarts the second.
        #expect(keys.handle(held(.brightnessDown), modifiers: [], snapshot: snap, now: 6.2, apply: never) == .passed)
        #expect(keys.handle(up(.brightnessDown), modifiers: [], snapshot: snap, now: 6.4, apply: never) == .passed)
        #expect(keys.handle(down(.brightnessDown), modifiers: [], snapshot: snap, now: 7.0, apply: never) == .passed)
        #expect(keys.handle(down(.brightnessDown), modifiers: [], snapshot: snap, now: 8.1, apply: applied()) == .consumed("hud"))
        // The output was quiet throughout.
        #expect(keys.handle(down(.mute), modifiers: [], snapshot: snap, now: 5.6, apply: applied()) == .consumed("hud"))
    }

    @Test func passedPressDropsClaimsOnItsControl() {
        let snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: applied()) == .consumed("hud"))
        // A shortcut press of the same control goes to macOS: the held Up's rest goes too.
        #expect(keys.handle(down(.mute), modifiers: [.command], snapshot: snap, now: 2.1, apply: never) == .passed)
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.2, apply: never) == .passed)
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snap, now: 2.3, apply: never) == .passed)
    }

    @Test func controlsAreIndependent() {
        let snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: applied()) == .consumed("hud"))
        #expect(keys.handle(down(.brightnessUp), modifiers: [.control], snapshot: snap, now: 2.1, apply: never) == .passed)
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.2, apply: applied()) == .consumed("hud"))
    }

    @Test func visibilityIsDecidedWhenTheKeyIsAccepted() {
        var keys = decider(snapshot())
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snapshot(visible: false), now: 2, apply: never) == .passed)
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snapshot(), now: 2.1, apply: never) == .passed)
        // A press Lilt took keeps its first decision through its repeats.
        #expect(keys.handle(down(.brightnessUp), modifiers: [], snapshot: snapshot(), now: 2, apply: applied()) == .consumed("hud"))
        #expect(keys.handle(held(.brightnessUp), modifiers: [], snapshot: snapshot(visible: false), now: 2.1, apply: applied())
            == .consumed("hud"))
    }

    @Test func anUnavailableControlIsMacOSs() {
        var keys = decider(snapshot(output: nil, display: nil, keyboard: nil))
        let snap = snapshot(output: nil, display: nil, keyboard: nil)
        for key in MediaKey.allCases {
            #expect(keys.handle(down(key), modifiers: [], snapshot: snap, now: 5, apply: never) == .passed)
        }
        // Mute alone needs a settable mute; up and down need a settable volume.
        let muteOnly = snapshot(output: .init(device: 40, elements: [], hasMute: true, muteSettable: true))
        var other = decider(muteOnly)
        #expect(other.handle(down(.soundUp), modifiers: [], snapshot: muteOnly, now: 5, apply: never) == .passed)
        #expect(other.handle(down(.mute), modifiers: [], snapshot: muteOnly, now: 6.1, apply: applied()) == .consumed("hud"))
    }

    @Test func stepsReachTheApply() {
        let snap = snapshot()
        var keys = decider(snap)
        var seen: [Int] = []
        let record: (MediaKey, Int) -> KeyTransaction<String> = { _, steps in seen.append(steps); return KeyTransaction(.applied("hud")) }
        _ = keys.handle(down(.soundUp), modifiers: [.shift, .option], snapshot: snap, now: 2, apply: record)
        _ = keys.handle(down(.brightnessUp), modifiers: [.shift], snapshot: snap, now: 2, apply: record)
        #expect(seen == [64, 16])
    }

    // MARK: Outcomes

    @Test func unchangedPassesTheEventAndLatches() {
        let snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundDown), modifiers: [], snapshot: snap, now: 2, apply: refused) == .passed)
        #expect(keys.handle(held(.soundDown), modifiers: [], snapshot: snap, now: 2.1, apply: never) == .passed)
        #expect(keys.handle(up(.soundDown), modifiers: [], snapshot: snap, now: 2.2, apply: never) == .passed)
        // Latched: long quiet is not enough.
        #expect(keys.handle(down(.soundDown), modifiers: [], snapshot: snap, now: 30, apply: never) == .passed)
        #expect(keys.ownership.owner(.output, now: 30, hudVisible: true, available: true) == .macOS(.latched))
        #expect(keys.ownership.owner(.brightness, now: 30, hudVisible: true, available: true) == .lilt)
    }

    @Test func uncertainConsumesShowsTheReadbackAndLatches() {
        let snap = snapshot()
        var keys = decider(snap)
        let partial: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in KeyTransaction(.uncertain("readback")) }
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: partial) == .consumed("readback"))
        // The rest of the press is macOS's, and so is the control.
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.1, apply: never) == .passed)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 9, apply: never) == .passed)
        let unread: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in KeyTransaction(.uncertain(nil)) }
        #expect(keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 2, apply: unread) == .consumed(nil))
    }

    @Test func aSlowTransactionLatches() {
        let snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 2, apply: applied(duration: 0.3)) == .consumed("hud"))
        #expect(keys.handle(held(.brightnessUp), modifiers: [], snapshot: snap, now: 2.4, apply: never) == .passed)
        #expect(keys.ownership.owner(.brightness, now: 10, hudVisible: true, available: true) == .macOS(.latched))
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: applied(duration: 0.2)) == .consumed("hud"))
        #expect(!keys.ownership.isLatched(.output))
    }

    /// At 100 %, a Down Lilt cannot apply and then an Up: each key is answered in its place, and
    /// the Up waits for the Down's quiet second, so macOS applies the Down before Lilt the Up.
    @Test func aBurstAcrossAHandOverKeepsOrder() {
        let snap = snapshot()
        var keys = decider(snap)
        var level = 1.0
        var stream: [String] = []
        let events: [(MediaKeyPress, Double, Bool)] = [(down(.soundDown), 2, false), (up(.soundDown), 2.05, true),
                                                       (down(.soundUp), 2.1, true), (up(.soundUp), 2.15, true)]
        for (press, time, works) in events {
            let outcome = keys.handle(press, modifiers: [], snapshot: snap, now: time) { key, steps -> KeyTransaction<Double> in
                guard works else { return KeyTransaction(.unchanged) }
                level = LevelStep.next(from: level, key.direction!, steps: steps)
                return KeyTransaction(.applied(level))
            }
            if outcome.isConsumed {
                stream.append("lilt")
            } else {
                if press.isDown, let direction = press.key.direction { level = LevelStep.next(from: level, direction, steps: 16) }
                stream.append("macOS")
            }
        }
        #expect(stream == ["macOS", "macOS", "macOS", "macOS"])
        #expect(level == 1)
    }

    // MARK: Generations

    @Test func anOutputChangeStartsAGeneration() {
        var snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: refused) == .passed)
        #expect(keys.ownership.isLatched(.output))
        // AirPods connect at 10: the latch clears, and the new output is macOS's for a second.
        snap.setOutput(.init(device: 77, name: "AirPods", elements: [1, 2], hasMute: false, muteSettable: false), now: 10)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 10.5, apply: never) == .passed)
        #expect(!keys.ownership.isLatched(.output))
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 11.6, apply: applied()) == .consumed("hud"))
    }

    @Test func anOutputThatMovedUnseenPassesAndStartsAGeneration() {
        var snap = snapshot()
        var keys = decider(snap)
        let moved: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in KeyTransaction(.outputChanged) }
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: applied()) == .consumed("hud"))
        // AirPods became the default before main heard: the held key's repeat goes to macOS.
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.1, apply: moved) == .passed)
        #expect(!keys.ownership.isLatched(.output))
        #expect(keys.handle(up(.soundUp), modifiers: [], snapshot: snap, now: 2.15, apply: never) == .passed)
        // The output is macOS's for a second, restarted when main's snapshot catches up.
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2.8, apply: never) == .passed)
        snap.setOutput(.init(device: 77, name: "AirPods", elements: [0], hasMute: true, muteSettable: true), now: 3)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 3.5, apply: never) == .passed)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 4.6, apply: applied()) == .consumed("hud"))
        // Brightness was not affected.
        #expect(keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 2.2, apply: applied()) == .consumed("hud"))
    }

    @Test func aSetterErrorConsumesAndLatches() {
        let snap = snapshot()
        var keys = decider(snap)
        let failed: (MediaKey, Int) -> KeyTransaction<String> = { _, _ in KeyTransaction(.uncertain(nil)) }
        #expect(keys.handle(down(.mute), modifiers: [], snapshot: snap, now: 2, apply: failed) == .consumed(nil))
        #expect(keys.ownership.isLatched(.output))
        #expect(keys.handle(up(.mute), modifiers: [], snapshot: snap, now: 2.1, apply: never) == .passed)
    }

    @Test func aGenerationDropsClaimsOnItsControl() {
        var snap = snapshot()
        var keys = decider(snap)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: applied()) == .consumed("hud"))
        snap.setOutput(.init(device: 77, elements: [0], hasMute: true, muteSettable: true), now: 2.1)
        #expect(keys.handle(held(.soundUp), modifiers: [], snapshot: snap, now: 2.2, apply: never) == .passed)
    }

    @Test func sameDeviceNewCapabilitiesIsNoGeneration() {
        var snap = snapshot()
        let generation = snap.outputGeneration
        snap.setOutput(.init(device: 40, elements: [1, 2], hasMute: true, muteSettable: false), now: 5)
        #expect(snap.outputGeneration == generation)
        snap.setOutput(nil, now: 6)
        #expect(snap.outputGeneration == generation + 1 && snap.outputSince == 6)
    }

    @Test func reenablingStartsAGenerationOfEveryControl() {
        let snap = snapshot()
        var keys = decider(snap)
        _ = keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 2, apply: refused)
        _ = keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 2, apply: applied())
        keys.restartAll(now: 20)
        #expect(!keys.ownership.isLatched(.output))
        // The held brightness key's rest is macOS's, and both controls are, for a second.
        #expect(keys.handle(held(.brightnessUp), modifiers: [], snapshot: snap, now: 20.2, apply: never) == .passed)
        #expect(keys.handle(down(.soundUp), modifiers: [], snapshot: snap, now: 20.5, apply: never) == .passed)
        #expect(keys.handle(down(.mute), modifiers: [], snapshot: snap, now: 21.6, apply: applied()) == .consumed("hud"))
    }

    // MARK: Reporting

    @Test func ownersNameTheReason() {
        let snap = snapshot(output: nil)
        var keys = decider(snap)
        #expect(keys.ownership.owners(snapshot: snap, now: 0.5) == [
            .output: .macOS(.unavailable),
            .brightness: .macOS(.quiet),
            .keyboardBrightness: .macOS(.quiet),
        ])
        #expect(keys.ownership.owners(snapshot: snap, now: 2)[.brightness] == .lilt)
        #expect(keys.ownership.owners(snapshot: snap, now: 2)[.keyboardBrightness] == .lilt)
        #expect(keys.ownership.owners(snapshot: snapshot(visible: false), now: 2)[.brightness] == .macOS(.hidden))
        _ = keys.handle(down(.brightnessUp), modifiers: [], snapshot: snap, now: 2, apply: refused)
        #expect(keys.ownership.owners(snapshot: snap, now: 9)[.brightness] == .macOS(.latched))
        #expect(keys.ownership.owners(snapshot: snap, now: 9)[.keyboardBrightness] == .lilt)
        #expect(keys.handle(down(.keyboardBrightnessUp), modifiers: [], snapshot: snap, now: 9, apply: applied()) == .consumed("hud"))
    }

    @Test func ownersSeeADeviceChangeBeforeTheNextKey() {
        var snap = snapshot()
        let keys = decider(snap)
        snap.setOutput(.init(device: 77, elements: [0], hasMute: false, muteSettable: false), now: 30)
        #expect(keys.ownership.owners(snapshot: snap, now: 30.5)[.output] == .macOS(.quiet))
        #expect(keys.ownership.owners(snapshot: snap, now: 31.5)[.output] == .lilt)
    }

    @Test func outcomeKnowsWhetherItConsumed() {
        #expect(MediaKeyOutcome<Int>.consumed(nil).isConsumed)
        #expect(!MediaKeyOutcome<Int>.passed.isConsumed)
    }

    // MARK: Observed brightness with the tap

    @Test func withTheTapOnlyAPassedBrightnessKeyShowsAChange() {
        #expect(ObservedBrightness.tapAllows(changeAt: 10.4, lastPassedKey: 10))
        #expect(ObservedBrightness.tapAllows(changeAt: 11, lastPassedKey: 10))
        #expect(!ObservedBrightness.tapAllows(changeAt: 11.2, lastPassedKey: 10))
        #expect(!ObservedBrightness.tapAllows(changeAt: 9.8, lastPassedKey: 10))
        // Never passed one: every observed change is ambient or Lilt's own.
        #expect(!ObservedBrightness.tapAllows(changeAt: 10, lastPassedKey: nil))
    }
}
