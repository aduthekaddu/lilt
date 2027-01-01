import Testing
@testable import LiltCore

@Suite("Mixer")
struct MixerTests {
    private static let music = "/System/Applications/Music.app", browser = "/Applications/Browser.app"

    private func process(_ id: UInt32, _ owner: String, plays: Bool = true, on device: UInt32? = 7) -> SoundProcess {
        SoundProcess(id: id, owner: owner, isPlaying: plays, device: device)
    }

    private func ledger(_ processes: [SoundProcess], access: MixerLedger.Access = .granted) -> MixerLedger {
        var ledger = MixerLedger(access: access)
        ledger.took(processes) { _ in false }
        return ledger
    }

    @Test func showsTheAppsThatPlayInTheOrderInWhichTheyBegan() {
        var ledger = ledger([process(1, Self.music), process(2, Self.browser, plays: false)])
        #expect(ledger.apps.map(\.name) == ["Music"])
        ledger.took([process(2, Self.browser), process(1, Self.music)]) { _ in false }
        #expect(ledger.apps.map(\.name) == ["Music", "Browser"])
    }

    @Test func theHelpersOfAnAppAreOneRow() {
        let ledger = ledger([process(3, Self.browser, plays: false, on: nil), process(2, Self.browser, on: 9)])
        #expect(ledger.apps.count == 1)
        #expect(ledger.apps.first?.isPlaying == true)
    }

    @Test(arguments: ["/usr/sbin/systemsoundserverd", "/System/Library/CoreServices/helper", "/usr/libexec/avconferenced"])
    func theServicesOfMacOSAreNoApps(_ path: String) {
        #expect(ledger([process(1, path)]).apps.isEmpty)
    }

    @Test func nothingIsDoneToAnAppAtFullVolume() {
        var ledger = ledger([process(1, Self.music), process(2, Self.browser)])
        #expect(ledger.plans.isEmpty && !ledger.isNeeded)
        ledger.setVolume(0.5, of: Self.music)
        #expect(ledger.plans.keys.sorted() == [Self.music] && ledger.isNeeded)
        ledger.setVolume(1, of: Self.music)
        #expect(ledger.plans.isEmpty && !ledger.isNeeded)
    }

    @Test func aPlanHasEveryHelperAndTheDeviceOfTheOneThatPlays() {
        var ledger = ledger([process(5, Self.browser, plays: false, on: 1), process(2, Self.browser, on: 9)])
        ledger.setVolume(0.5, of: Self.browser)
        let plan = ledger.plans[Self.browser]
        #expect(plan?.processes == [2, 5] && plan?.device == 9 && plan?.isPlaying == true)
    }

    /// Ten decibels less sound half as loud.
    @Test func halfWayIsHalfAsLoud() throws {
        var ledger = ledger([process(1, Self.music)])
        ledger.setVolume(0.5, of: Self.music)
        let gain = try #require(ledger.plans[Self.music]?.gain)
        #expect(abs(gain - 0.315) < 0.001)
        ledger.setVolume(-3, of: Self.music)
        #expect(ledger.plans[Self.music]?.gain == 0)
    }

    @Test func aMutedAppComesBackAsLoudAsItWas() {
        var ledger = ledger([process(1, Self.music)])
        ledger.setVolume(0.4, of: Self.music)
        ledger.toggleMute(of: Self.music)
        #expect(ledger.plans[Self.music]?.gain == 0)
        #expect(ledger.apps[0].volume == 0.4)
        ledger.toggleMute(of: Self.music)
        #expect(ledger.apps[0].volume == 0.4 && !ledger.apps[0].isMuted)
    }

    @Test func draggingAMutedAppMakesItHeard() {
        var ledger = ledger([process(1, Self.music)])
        ledger.toggleMute(of: Self.music)
        ledger.setVolume(0.3, of: Self.music)
        #expect(!ledger.apps[0].isMuted && ledger.apps[0].volume == 0.3)
    }

    @Test func anAppDraggedToNothingComesBackWhole() {
        var ledger = ledger([process(1, Self.music)])
        ledger.setVolume(0, of: Self.music)
        ledger.toggleMute(of: Self.music)
        #expect(ledger.apps[0].isUntouched)
    }

    @Test func muteLastsUntilTheAppQuits() {
        var ledger = ledger([process(1, Self.browser)])
        ledger.toggleMute(of: Self.browser)
        // Its last tab fell silent, and its helper closed the sound.
        ledger.took([]) { $0 == Self.browser }
        #expect(ledger.apps.first?.isMuted == true && ledger.plans.isEmpty && ledger.isNeeded)
        // Another helper opens it again.
        ledger.took([process(8, Self.browser)]) { _ in true }
        #expect(ledger.plans[Self.browser]?.processes == [8] && ledger.plans[Self.browser]?.gain == 0)
        ledger.took([]) { _ in false }
        #expect(ledger.apps.isEmpty && !ledger.isNeeded)
        // It starts afresh.
        ledger.took([process(9, Self.browser)]) { _ in true }
        #expect(ledger.apps.first?.isUntouched == true)
    }

    @Test func whatStoppedStaysOnThePageUntilItCloses() {
        var ledger = ledger([process(1, Self.music), process(2, Self.browser)])
        ledger.setVolume(0.5, of: Self.browser)
        ledger.took([process(1, Self.music, plays: false), process(2, Self.browser, plays: false)]) { _ in true }
        #expect(ledger.apps.count == 2)
        #expect(ledger.plans[Self.browser]?.isPlaying == false)
        ledger.closed()
        #expect(ledger.apps.map(\.name) == ["Browser"])
    }

    @Test func nothingIsSilencedBeforeSomethingWasHeard() {
        var ledger = ledger([process(1, Self.music), process(2, Self.browser, plays: false)], access: .unknown)
        #expect(ledger.question == nil)
        ledger.setVolume(0.5, of: Self.music)
        #expect(ledger.plans.isEmpty)
        #expect(ledger.question == [1])
        ledger.heard(true)
        #expect(ledger.question == nil)
        #expect(ledger.plans[Self.music]?.gain ?? 1 < 1)
    }

    @Test func toMuteTakesNobodysLeave() {
        var ledger = ledger([process(1, Self.music), process(2, Self.browser)], access: .unknown)
        ledger.toggleMute(of: Self.music)
        #expect(ledger.question == nil && ledger.plans[Self.music]?.gain == 0)
        // The other one is asked for and not allowed. The first stays as the user wanted it.
        ledger.setVolume(0.5, of: Self.browser)
        #expect(ledger.question == [2] && ledger.plans.keys.sorted() == [Self.music])
        ledger.heard(false)
        #expect(ledger.apps.map(\.isUntouched) == [false, true] && ledger.plans[Self.music]?.gain == 0)
    }

    /// An app that is silent itself says nothing about the leave.
    @Test func itListensOnlyToAnAppThatPlays() {
        var ledger = ledger([process(1, Self.music)], access: .unknown)
        ledger.took([process(1, Self.music, plays: false)]) { _ in true }
        ledger.setVolume(0.5, of: Self.music)
        #expect(ledger.question == nil && ledger.plans.isEmpty)
        ledger.took([process(1, Self.music)]) { _ in true }
        #expect(ledger.question == [1])
    }

    @Test func withoutTheLeaveEveryAppIsAsLoudAsBefore() {
        var ledger = ledger([process(1, Self.music)], access: .unknown)
        ledger.setVolume(0.2, of: Self.music)
        ledger.heard(false)
        #expect(ledger.access == .refused && ledger.apps[0].isUntouched)
        #expect(ledger.plans.isEmpty && ledger.question == nil)
        // The user allowed it meanwhile, and tries again.
        ledger.setVolume(0.5, of: Self.music)
        #expect(ledger.question == [1])
    }
}
