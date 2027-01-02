import CoreAudio
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Mixer desk")
struct MixerDeskTests {
    private final class Hands: MixerHands {
        var plans: [String: VolumePlan] = [:]
        var asked: [[UInt32]] = []
        var answer: (@MainActor (Bool) -> Void)?

        func listen(to processes: [UInt32], answer: @escaping @MainActor (Bool) -> Void) {
            asked.append(processes)
            self.answer = answer
        }
        func follow(_ plans: [String: VolumePlan]) { self.plans = plans }
        func peak(of app: String) -> Float { 0 }
    }

    private static let music = "/System/Applications/Music.app", browser = "/Applications/Browser.app"
    private final class Running { var apps: Set<String> = [music, browser] }

    private let hands = Hands(), leave = SoundLeave(), running = Running(), desk: MixerDesk

    init() {
        desk = MixerDesk(hands: hands, leave: leave, runs: { [running] in running.apps.contains($0) }, looks: false)
        desk.start()
        desk.setWatching(true)
        play(Self.music, Self.browser)
    }

    private func play(_ apps: String...) {
        desk.took(apps.enumerated().map { SoundProcess(id: UInt32($0.offset + 1), owner: $0.element, isPlaying: true, device: 5) })
    }

    @Test func theFirstAppIsTurnedDownOnceLiltHeardIt() {
        desk.setVolume(0.5, of: Self.music)
        #expect(hands.asked == [[1]] && desk.isAsking && hands.plans.isEmpty)
        // The slider moves on while macOS asks. It is asked once.
        desk.setVolume(0.4, of: Self.music)
        #expect(hands.asked.count == 1)
        hands.answer?(true)
        #expect(!desk.isAsking && hands.plans.keys.sorted() == [Self.music] && leave.state == .given)
        desk.setVolume(0.4, of: Self.browser)
        #expect(hands.asked.count == 1 && hands.plans.count == 2)
    }

    @Test func withoutTheLeaveNoAppLosesItsSound() {
        desk.setVolume(0.5, of: Self.music)
        hands.answer?(false)
        #expect(hands.plans.isEmpty && desk.ledger.access == .refused && leave.state == .missing)
        #expect(desk.ledger.apps.allSatisfy { $0.isUntouched })
        desk.setVolume(0.5, of: Self.music)
        #expect(hands.asked.count == 2)
    }

    /// Silence says nothing once the app has stopped.
    @Test func anAppThatStopsDuringTheQuestionIsAskedAgain() {
        desk.setVolume(0.5, of: Self.music)
        desk.took([SoundProcess(id: 1, owner: Self.music, isPlaying: false)])
        hands.answer?(false)
        #expect(desk.ledger.access == .unknown && desk.ledger.apps.first?.volume == 0.5)
        play(Self.music)
        #expect(hands.asked.count == 2)
    }

    @Test func whatTheBarsHeardCountsToo() {
        leave.heard(true)
        desk.setVolume(0.5, of: Self.music)
        #expect(hands.asked.isEmpty && hands.plans.count == 1)
    }

    @Test func toMuteNobodyIsAsked() {
        desk.toggleMute(of: Self.music)
        #expect(hands.asked.isEmpty && hands.plans[Self.music]?.gain == 0)
    }

    @Test func anAppStaysTurnedDownWhileThePageIsClosed() {
        desk.toggleMute(of: Self.music)
        desk.took([SoundProcess(id: 1, owner: Self.music, isPlaying: true, device: 5), SoundProcess(id: 2, owner: Self.browser, isPlaying: false)])
        desk.setWatching(false)
        #expect(desk.ledger.apps.map(\.id) == [Self.music] && hands.plans.count == 1)
        // It is still looked after: another helper of it opens the sound.
        desk.took([SoundProcess(id: 9, owner: Self.music, isPlaying: true, device: 5)])
        #expect(hands.plans[Self.music]?.processes == [9])
    }

    /// An app that closes its sound keeps its volume, as a browser does between two songs. One that quits does not.
    @Test func anAppThatQuitsTakesItsVolumeWithIt() {
        desk.toggleMute(of: Self.music)
        play()
        #expect(desk.ledger.apps.first?.isMuted == true && hands.plans.isEmpty)
        running.apps = [Self.browser]
        desk.appQuit()
        #expect(!desk.ledger.apps.contains { $0.id == Self.music })
        play(Self.music)
        #expect(desk.ledger.apps.first { $0.id == Self.music }?.isMuted == false && hands.plans.isEmpty)
    }

    @Test func offMeansThatEveryAppSoundsAsBefore() {
        desk.toggleMute(of: Self.music)
        desk.stop()
        #expect(hands.plans.isEmpty && desk.ledger.apps.isEmpty)
        // A report that was on its way.
        play(Self.music)
        #expect(desk.ledger.apps.isEmpty)
    }

    @Test func manyAppsKeepThoseThatPlay() {
        var ledger = MixerLedger()
        let names = (1...6).map { "/Applications/\($0).app" }
        ledger.took(names.enumerated().map { SoundProcess(id: UInt32($0.offset), owner: $0.element, isPlaying: true) }) { _ in true }
        #expect(MixerExpanded.shown(Array(ledger.apps.prefix(4))).count == 4)
        ledger.took(names.enumerated().map { SoundProcess(id: UInt32($0.offset), owner: $0.element, isPlaying: $0.offset > 1) }) { _ in true }
        #expect(MixerExpanded.shown(ledger.apps).map(\.name) == ["3", "4", "5"])
    }

    @Test func theMeterIsInLoudness() {
        #expect(LevelMeterView.height(of: 0) == 0 && LevelMeterView.height(of: 1) == 1)
        #expect(LevelMeterView.height(of: 0.1) > 0.4 && LevelMeterView.height(of: 0.1) < 0.6)
    }
}

@Suite("Gain")
struct GainTests {
    /// Runs `input` (left and right by turns) through `gain` into buffers with so many channels each.
    private func render(_ gain: Gain, _ input: [Float], into channels: [Int], before: Int = 0) -> [[Float]] {
        let frames = input.count / 2
        let tapped = AudioBufferList.allocate(maximumBuffers: before + 1), played = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer { free(tapped.unsafeMutablePointer); free(played.unsafeMutablePointer) }
        var input = input, noise = [Float](repeating: 9, count: frames), outputs = channels.map { [Float](repeating: 7, count: $0 * frames) }
        return input.withUnsafeMutableBytes { input in
            noise.withUnsafeMutableBytes { noise in
                // A microphone of the output device comes before the tap.
                for index in 0..<before { tapped[index] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(noise.count), mData: noise.baseAddress) }
                tapped[before] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(input.count), mData: input.baseAddress)
                let places = outputs.indices.map { index in
                    let place = UnsafeMutablePointer<Float>.allocate(capacity: outputs[index].count)
                    place.initialize(from: outputs[index], count: outputs[index].count)
                    played[index] = AudioBuffer(mNumberChannels: UInt32(channels[index]), mDataByteSize: UInt32(outputs[index].count * 4), mData: place)
                    return place
                }
                gain.render(tapped, played)
                for index in outputs.indices {
                    outputs[index] = Array(UnsafeBufferPointer(start: places[index], count: outputs[index].count))
                    places[index].deallocate()
                }
                return outputs
            }
        }
    }

    private let steady = [Float](repeating: 1, count: 2_000)
    private let sides: [Float] = [[Float]](repeating: [0.2, 0.8], count: 100).flatMap { $0 }

    private func settled(_ target: Float) -> Gain {
        let gain = Gain()
        gain.target = target
        _ = render(gain, steady, into: [2])
        return gain
    }

    @Test func itComesInWithoutAClickAndThenKeepsToTheVolume() {
        let gain = Gain()
        gain.target = 0.5
        let sound = render(gain, steady, into: [2])[0]
        #expect(sound[0] < 0.01 && sound[1] == sound[0])
        #expect(zip(sound, sound.dropFirst(2)).allSatisfy { abs($1 - $0) < 0.003 })
        #expect(sound.suffix(200).allSatisfy { $0 == 0.5 })
        // The next portion goes on where this one ended.
        #expect(render(gain, steady, into: [2])[0].allSatisfy { $0 == 0.5 })
    }

    @Test func leftStaysLeft() {
        let gain = settled(1)
        #expect(render(gain, sides, into: [2])[0] == sides)
        // A device with a buffer for each channel.
        #expect(render(gain, sides, into: [1, 1]).map { $0[50] } == [0.2, 0.8])
    }

    /// Some devices with one channel name it twice, and some name a second one that they do not have.
    @Test(arguments: [0, 1]) func oneSpeakerPlaysBothSides(right: Int) {
        let gain = settled(1)
        gain.channels = (0, right)
        let sound = render(gain, sides, into: [1])[0]
        #expect(sound.allSatisfy { abs($0 - 0.5) < 1e-6 })
    }

    @Test func theOtherOutputsOfAnInterfaceAreSilent() {
        let gain = settled(1)
        gain.channels = (2, 3)
        let sound = render(gain, steady, into: [4])[0]
        #expect(Array(sound.prefix(4)) == [0, 0, 1, 1])
        // Speakers that are not there.
        gain.channels = (6, 7)
        #expect(render(gain, steady, into: [4])[0].allSatisfy { $0 == 0 })
    }

    /// The tap of one device has all of its channels, and every one of them stays where it is.
    @Test func aDeviceIsPlayedChannelByChannel() {
        let gain = settled(0.5)
        gain.channels = (1, 0)
        #expect(render(gain, sides, into: [2])[0].prefix(4) == [0.1, 0.4, 0.1, 0.4])
    }

    @Test func aMicrophoneBeforeTheTapIsNotPlayed() {
        #expect(render(settled(0.25), steady, into: [2], before: 1)[0].allSatisfy { $0 == 0.25 })
    }

    @Test func thePeakIsThatOfTheSoundItselfAndReadOnce() {
        let gain = settled(0.1)
        #expect(gain.takePeak() == 1 && gain.takePeak() == 0)
    }
}
