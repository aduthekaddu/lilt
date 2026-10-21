import Testing
@testable import LiltCore

@Suite("Media keys")
struct MediaKeysTests {
    private func data1(_ code: Int, state: Int, repeating: Bool = false) -> Int {
        code << 16 | state << 8 | (repeating ? 1 : 0)
    }

    private func down(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true) }
    private func held(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: true, isRepeat: true) }
    private func up(_ key: MediaKey) -> MediaKeyPress { MediaKeyPress(key: key, isDown: false) }

    // MARK: Decoding

    @Test func decodesVolumeAndBrightnessKeys() {
        let codes: [(Int, MediaKey)] = [(0, .soundUp), (1, .soundDown), (7, .mute), (2, .brightnessUp), (3, .brightnessDown)]
        for (code, key) in codes {
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xA)) == MediaKeyPress(key: key, isDown: true))
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xB)) == MediaKeyPress(key: key, isDown: false))
        }
    }

    @Test func aHeldKeyRepeatsAsKeyDowns() {
        let press = MediaKeyPress(subtype: 8, data1: data1(0, state: 0xA, repeating: true))
        #expect(press == MediaKeyPress(key: .soundUp, isDown: true, isRepeat: true))
    }

    @Test func leavesOtherEventsAlone() {
        // Keyboard illumination up, down and toggle; play, next, previous.
        for code in [21, 22, 23, 16, 17, 18, 19, 20] {
            #expect(MediaKeyPress(subtype: 8, data1: data1(code, state: 0xA)) == nil)
        }
        // Other system-defined subtypes (e.g. 7, mouse buttons) and unknown key states.
        #expect(MediaKeyPress(subtype: 7, data1: data1(0, state: 0xA)) == nil)
        #expect(MediaKeyPress(subtype: 8, data1: data1(0, state: 0x5)) == nil)
    }

    // MARK: Taking presses

    @Test func aTakenPressIsTakenWhole() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.soundUp), modifiers: [], eligible: true) == .apply(press: 1))
        #expect(claims.decide(held(.soundUp), modifiers: [], eligible: true) == .apply(press: 1))
        #expect(claims.decide(up(.soundUp), modifiers: [], eligible: true) == .consume(press: 1))
        // The press is over; a stray key up now belongs to the system.
        #expect(claims.decide(up(.soundUp), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(down(.soundUp), modifiers: [], eligible: true) == .apply(press: 2))
    }

    @Test func aPassedPressIsPassedWhole() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.brightnessDown), modifiers: [], eligible: false) == .pass)
        #expect(claims.decide(held(.brightnessDown), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(up(.brightnessDown), modifiers: [], eligible: true) == .pass)
    }

    @Test func pressesOfDifferentKeysAreIndependent() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.soundUp), modifiers: [], eligible: true) == .apply(press: 1))
        #expect(claims.decide(down(.mute), modifiers: [], eligible: false) == .pass)
        #expect(claims.decide(up(.mute), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(up(.soundUp), modifiers: [], eligible: true) == .consume(press: 1))
    }

    @Test func heldKeyReturnsWhenHUDHides() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.soundUp), modifiers: [], eligible: true) == .apply(press: 1))
        #expect(claims.decide(held(.soundUp), modifiers: [], eligible: true) == .apply(press: 1))
        // The island opened under the held key: the rest of the press is the system's,
        // even if the HUD could show again before the key comes up.
        #expect(claims.decide(held(.soundUp), modifiers: [], eligible: false) == .pass)
        #expect(claims.decide(held(.soundUp), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(up(.soundUp), modifiers: [], eligible: true) == .pass)
    }

    @Test func keyUpPassesOnceHUDHides() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.brightnessUp), modifiers: [], eligible: true) == .apply(press: 1))
        #expect(claims.decide(up(.brightnessUp), modifiers: [], eligible: false) == .pass)
    }

    @Test func controlOrCommandPassThrough() {
        var claims = MediaKeyClaims()
        let shortcuts: [MediaKeyModifiers] = [[.control], [.command], [.control, .shift, .option], [.command, .shift], [.option]]
        for modifiers in shortcuts {
            #expect(claims.decide(down(.brightnessDown), modifiers: modifiers, eligible: true) == .pass)
            #expect(claims.decide(up(.brightnessDown), modifiers: modifiers, eligible: true) == .pass)
            #expect(claims.decide(down(.brightnessUp), modifiers: modifiers, eligible: true) == .pass)
            #expect(claims.decide(down(.soundUp), modifiers: modifiers, eligible: true) == .pass)
        }
        #expect(claims.decide(down(.brightnessUp), modifiers: [.shift, .option], eligible: true) == .apply(press: 1))
        #expect(claims.decide(down(.soundDown), modifiers: [.shift], eligible: true) == .apply(press: 2))
    }

    @Test func aHandedBackPressPasses() {
        var claims = MediaKeyClaims()
        #expect(claims.decide(down(.mute), modifiers: [], eligible: true) == .apply(press: 1))
        claims.handBack(1)
        #expect(claims.decide(held(.mute), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(up(.mute), modifiers: [], eligible: true) == .pass)
        #expect(claims.decide(down(.mute), modifiers: [], eligible: true) == .apply(press: 2))
    }

    @Test func eligibilityFollowsTheKey() {
        let all = MediaKeyEligibility(hudVisible: true, volume: true, mute: true, brightness: true)
        #expect(MediaKey.allCases.allSatisfy(all.allows))
        let muteOnly = MediaKeyEligibility(hudVisible: true, mute: true)
        #expect(muteOnly.allows(.mute))
        #expect(!muteOnly.allows(.soundUp) && !muteOnly.allows(.soundDown) && !muteOnly.allows(.brightnessUp))
        let hidden = MediaKeyEligibility(hudVisible: false, volume: true, mute: true, brightness: true)
        #expect(!MediaKey.allCases.contains(where: hidden.allows))
    }

    @Test func hudShowsOnlyWhereVisible() {
        var model = IslandModel(behavior: IslandBehavior(hudsInFullscreen: true))
        #expect(model.showsHUD)
        _ = model.reduce(.command(.expand), now: .now)
        #expect(!model.showsHUD)
        _ = model.reduce(.command(.collapse), now: .now)
        _ = model.reduce(.suppress(.fullscreen, true), now: .now)
        #expect(model.showsHUD)
        _ = model.reduce(.setBehavior(IslandBehavior(hudsInFullscreen: false)), now: .now)
        #expect(!model.showsHUD)
        _ = model.reduce(.suppress(.fullscreen, false), now: .now)
        _ = model.reduce(.suppress(.userHidden, true), now: .now)
        #expect(!model.showsHUD)
    }

    // MARK: Steps

    @Test func coarseAndFineSteps() {
        #expect(MediaKeyModifiers().steps == 16)
        #expect(MediaKeyModifiers.shift.steps == 16)
        #expect(MediaKeyModifiers.option.steps == 16)
        #expect(MediaKeyModifiers([.shift, .option]).steps == 64)
        #expect(LevelStep.next(from: 0.5, .up, steps: 16) == 9.0 / 16)
        #expect(LevelStep.next(from: 0.5, .down, steps: 16) == 7.0 / 16)
        #expect(LevelStep.next(from: 0.5, .up, steps: 64) == 33.0 / 64)
        #expect(LevelStep.next(from: 0.5, .down, steps: 64) == 31.0 / 64)
    }

    @Test func systemShortcutsStayTheSystems() {
        #expect(MediaKeyModifiers.option.isSystemShortcut)
        #expect(MediaKeyModifiers.control.isSystemShortcut)
        #expect(MediaKeyModifiers.command.isSystemShortcut)
        #expect(MediaKeyModifiers([.control, .shift]).isSystemShortcut)
        #expect(MediaKeyModifiers([.command, .shift, .option]).isSystemShortcut)
        #expect(!MediaKeyModifiers([.shift, .option]).isSystemShortcut)
        #expect(!MediaKeyModifiers.shift.isSystemShortcut)
        #expect(!MediaKeyModifiers().isSystemShortcut)
    }

    @Test func offStepValuesLandOnABoundary() {
        #expect(LevelStep.next(from: 0.30, .up, steps: 16) == 5.0 / 16)
        #expect(LevelStep.next(from: 0.30, .down, steps: 16) == 4.0 / 16)
        #expect(LevelStep.next(from: 0.01, .down, steps: 16) == 0)
        #expect(LevelStep.next(from: 0.99, .up, steps: 16) == 1)
        // A Float read back from the device sits a hair off the boundary it was set to.
        #expect(LevelStep.next(from: Double(Float(5.0 / 16)) + 1e-7, .up, steps: 16) == 6.0 / 16)
        #expect(LevelStep.next(from: 5.0 / 16 - 1e-7, .down, steps: 16) == 4.0 / 16)
    }

    @Test func stepsClampToTheRange() {
        #expect(LevelStep.next(from: 1, .up, steps: 16) == 1)
        #expect(LevelStep.next(from: 0, .down, steps: 64) == 0)
        #expect(LevelStep.next(from: 1.4, .down, steps: 16) == 15.0 / 16)
        #expect(LevelStep.next(from: -0.2, .up, steps: 16) == 1.0 / 16)
    }

    @Test func sixteenPressesCrossTheWholeRange() {
        var level = 0.0
        for _ in 0..<16 { level = LevelStep.next(from: level, .up, steps: 16) }
        #expect(level == 1)
        for _ in 0..<16 { level = LevelStep.next(from: level, .down, steps: 16) }
        #expect(level == 0)
    }

    @Test func channelsKeepTheirBalance() {
        #expect(LevelStep.next(channels: [0.25, 0.75], .up, steps: 16) == [0.3125, 0.8125])
        #expect(LevelStep.next(channels: [0.25, 0.75], .down, steps: 16) == [0.1875, 0.6875])
        // The loudest channel lands on a boundary; the other moves by the same amount.
        let offStep = LevelStep.next(channels: [0.2, 0.3], .up, steps: 16)
        #expect(offStep[1] == 5.0 / 16)
        #expect(abs(offStep[0] - (0.2 + (5.0 / 16 - 0.3))) < 1e-9)
        #expect(LevelStep.next(channels: [0.6], .up, steps: 16) == [LevelStep.next(from: 0.6, .up, steps: 16)])
        #expect(LevelStep.next(channels: [], .up, steps: 16) == [])
    }

    @Test func channelsClampAtTheEnds() {
        #expect(LevelStep.next(channels: [0.03125, 0.0625], .down, steps: 16) == [0, 0])
        #expect(LevelStep.next(channels: [0.9375, 0.875], .up, steps: 16) == [1, 0.9375])
    }

    // MARK: Changes

    @Test func muteTogglesAndKeepsTheLevel() {
        #expect(LevelChange.press(.mute, level: 0.4, isMuted: false, steps: 16) == LevelChange(level: 0.4, isMuted: true))
        #expect(LevelChange.press(.mute, level: 0.4, isMuted: true, steps: 16) == LevelChange(level: 0.4, isMuted: false))
    }

    @Test func steppingUnmutes() {
        #expect(LevelChange.press(.soundUp, level: 0.5, isMuted: true, steps: 16) == LevelChange(level: 9.0 / 16, isMuted: false))
        #expect(LevelChange.press(.soundDown, level: 0.5, isMuted: true, steps: 16) == LevelChange(level: 7.0 / 16, isMuted: false))
    }

    @Test func pressingAgainstTheLimitStretches() {
        #expect(LevelChange.press(.soundUp, level: 1, isMuted: false, steps: 16) == LevelChange(level: 1, isMuted: false, stretch: .up))
        #expect(LevelChange.press(.brightnessDown, level: 0, isMuted: false, steps: 64) == LevelChange(level: 0, isMuted: false, stretch: .down))
        // Away from the limit, or reaching it, is a change.
        #expect(LevelChange.press(.soundUp, level: 0, isMuted: false, steps: 16).stretch == nil)
        #expect(LevelChange.press(.soundUp, level: 15.0 / 16, isMuted: false, steps: 16) == LevelChange(level: 1, isMuted: false))
        #expect(LevelChange.press(.mute, level: 1, isMuted: false, steps: 16).stretch == nil)
    }

    @Test func mutedPressAtLimitUnmutes() {
        #expect(LevelChange.press(.soundUp, level: 1, isMuted: true, steps: 16) == LevelChange(level: 1, isMuted: false))
    }

    @Test func channelPressesStretchOnlyAtTheLimit() {
        let atTop = LevelChange.press(.soundUp, levels: [0.5, 1], isMuted: false, steps: 16)
        #expect(atTop == LevelChange(levels: [0.5, 1], isMuted: false, stretch: .up))
        #expect(atTop.level == 1)
        let balanced = LevelChange.press(.soundDown, levels: [0.25, 0.75], isMuted: false, steps: 16)
        #expect(balanced == LevelChange(levels: [0.1875, 0.6875], isMuted: false))
        #expect(LevelChange.press(.soundDown, levels: [0, 0], isMuted: false, steps: 16).stretch == .down)
        #expect(LevelChange.press(.mute, levels: [0.25, 0.75], isMuted: false, steps: 16)
            == LevelChange(levels: [0.25, 0.75], isMuted: true))
    }

    @Test func stretchPointsTheWayPressed() {
        #expect(HUDStretch(direction: .up, serial: 1).offset == HUDStretch.distance)
        #expect(HUDStretch(direction: .down, serial: 1).offset == -HUDStretch.distance)
        #expect(HUDStretch.distance == 6)
        #expect(MotionSystem().stretchReturn == MotionSystem().spring(.micro))
    }

    @Test func aRepeatedStretchIsANewHUDState() {
        let first = HUDState(kind: .volume, level: 1, stretch: HUDStretch(direction: .up, serial: 1))
        let second = HUDState(kind: .volume, level: 1, stretch: HUDStretch(direction: .up, serial: 2))
        #expect(first != second)
    }

    // MARK: Observed brightness

    /// What the window server reports for a type it does not track.
    private let untracked = 1e9

    @Test func observedBrightnessNeedsAKey() {
        var recency = ObservedBrightness()
        let shown1 = recency.showsHUD(mediaKeyAge: 0.2, inputAge: 0.2)
        #expect(shown1)
        #expect(recency.mediaKeysTracked)
        // Auto-brightness, dimming before sleep and the ramp after unlock come with no input.
        let shown2 = recency.showsHUD(mediaKeyAge: 300, inputAge: 300)
        #expect(!shown2)
        let shown3 = recency.showsHUD(mediaKeyAge: 1.2, inputAge: 1.2)
        #expect(!shown3)
        let shown4 = recency.showsHUD(mediaKeyAge: -1, inputAge: -1)
        #expect(!shown4)
        let shown5 = recency.showsHUD(mediaKeyAge: 1, inputAge: 1)
        #expect(shown5)
    }

    @Test func unrelatedInputNoLongerCounts() {
        var recency = ObservedBrightness()
        _ = recency.showsHUD(mediaKeyAge: 0.1, inputAge: 0.1)
        // Typing or moving the mouse while the ambient sensor changes brightness.
        let shown6 = recency.showsHUD(mediaKeyAge: 40, inputAge: 0.05)
        #expect(!shown6)
    }

    @Test func untrackedMediaKeysFallBackToAnyInput() {
        var recency = ObservedBrightness()
        // The window server never reports a fresh system-defined age: a real key still shows,
        // through the any-input age, and an automatic change with no input still does not.
        let shown7 = recency.showsHUD(mediaKeyAge: untracked, inputAge: 0.1)
        #expect(shown7)
        let shown8 = recency.showsHUD(mediaKeyAge: untracked, inputAge: 30)
        #expect(!shown8)
        #expect(!recency.mediaKeysTracked)
    }

    @Test func recencyComesFromTheSampledAge() {
        // A press 0.4 s before the change still counts after a 0.8 s wait for the main thread,
        // where an age read on arrival (1.2 s) would have dropped its HUD.
        let sampled = 0.4, delivery = 0.8
        var onTime = ObservedBrightness(), late = ObservedBrightness()
        let shown9 = onTime.showsHUD(mediaKeyAge: sampled, inputAge: sampled)
        #expect(shown9)
        let shown10 = late.showsHUD(mediaKeyAge: sampled + delivery, inputAge: sampled + delivery)
        #expect(!shown10)
    }
}
