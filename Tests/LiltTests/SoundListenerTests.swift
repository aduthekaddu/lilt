import CoreAudio
import LiltCore
import Testing
@testable import Lilt

/// Gives no sound by itself. A test puts some into its tail.
final class StillEar: SoundEar {
    private(set) var players: [String?] = []
    private(set) var closes = 0
    private(set) var tail: SoundTail?
    /// What a test does not answer stays unanswered, as while macOS asks the user.
    private(set) var answer: (@MainActor ((rate: Double, delay: Double)?) -> Void)?

    func open(_ player: String?, into tail: SoundTail, opened: @escaping @MainActor ((rate: Double, delay: Double)?) -> Void) {
        players.append(player)
        self.tail = tail
        answer = opened
    }

    func close() { closes += 1 }

    /// A tone for so many seconds, or silence when it has no size.
    func play(_ hertz: Double, _ size: Float = 0.5, for seconds: Double) {
        let samples = (0..<Int(seconds * 48_000)).flatMap { frame in
            [Float](repeating: size * Float(sin(2 * .pi * hertz * Double(frame) / 48_000)), count: 2)
        }
        tail?.hear(samples)
    }
}

extension SoundTail {
    /// Left and right by turns, in the small portions Core Audio has.
    func hear(_ samples: [Float]) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: 4096) {
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(min(4096, bytes.count - start)), mData: bytes.baseAddress! + start)
                append(list)
                free(list.unsafeMutablePointer)
            }
        }
    }
}

@MainActor
@Suite("Sound listener")
final class SoundListenerTests {
    private final class Follower: SoundFollower {
        var calls = 0
        func soundChanged() { calls += 1 }
    }

    private let ear = StillEar(), leave = SoundLeave(), follower = Follower()
    private var clock = 100.0
    private lazy var listener = SoundListener(ear: ear, leave: leave, now: { [unowned self] in clock })

    /// So many pictures, a thirtieth of a second apart. Returns the last.
    @discardableResult
    private func draw(_ pictures: Int = 1) -> SIMD4<Float>? {
        var heights: SIMD4<Float>?
        for _ in 0..<pictures {
            clock += 1 / 30
            heights = listener.heights(at: clock)
        }
        return heights
    }

    private func open(delay: Double = 0) {
        listener.join(follower, player: "player")
        ear.answer?((48_000, delay))
    }

    @Test func itListensOnlyWhileSomebodyFollows() async {
        #expect(ear.players.isEmpty)
        let other = Follower()
        listener.join(follower, player: "player")
        listener.join(other, player: "player")
        #expect(ear.players == ["player"])
        listener.leave(ObjectIdentifier(follower))
        #expect(listener.isListening)
        // The bars of one page go, and those of the next come.
        listener.leave(ObjectIdentifier(other))
        listener.join(follower, player: "player")
        try? await Task.sleep(for: .seconds(SoundListener.lingers * 1.5))
        #expect(listener.isListening && ear.closes == 0 && ear.players.count == 1)
        listener.leave(ObjectIdentifier(follower))
        #expect(await until { ear.closes == 1 })
        #expect(!listener.isListening)
        #expect(SoundListener.lingers <= 0.3)
    }

    @Test func itFollowsThePlayer() {
        listener.join(follower, player: "player")
        listener.join(follower, player: "another")
        #expect(ear.players == ["player", "another"])
    }

    @Test func theBarOfTheSoundRises() throws {
        open()
        ear.play(80, for: 0.3)
        let bass = try #require(draw(6))
        #expect(bass[0] > 0.3 && bass[2] < 0.05 && bass[3] < 0.05)
        #expect(leave.state == .given)
        ear.play(1_000, for: 0.3)
        let voice = try #require(draw(20))
        #expect(voice[2] > 0.3 && voice[0] < 0.1)
    }

    /// Wireless headphones play a fifth of a second late. The bars wait as long.
    @Test func theBarsMoveWhenTheSoundIsHeard() throws {
        open(delay: 0.25)
        ear.play(80, for: 1)
        ear.play(80, 0, for: 0.15)
        let before = try #require(draw(6))
        #expect(before[0] > 0.3)
        ear.play(80, 0, for: 0.25)
        let after = try #require(draw(20))
        #expect(after[0] < 0.1)
    }

    @Test func theyMoveByThemselvesWhileNothingCanBeHeard() {
        listener.join(follower, player: "player")
        // macOS asks the user, who takes their time.
        #expect(draw(300) == nil && !listener.isDeaf && leave.state == .unknown)
        ear.answer?((48_000, 0))
        ear.play(80, 0, for: 1)
        #expect(draw(10) == nil && !listener.isDeaf)
        #expect(draw(50) == nil && listener.isDeaf && leave.state == .missing)
        // Nothing changes that, so it stops listening in vain.
        listener.songChanged()
        #expect(ear.closes == 0 && ear.players.count == 1)
        draw(400)
        #expect(ear.closes == 1)
        draw(400)
        #expect(ear.closes == 1)
        // The next song is another try, as the user may have allowed it since.
        listener.songChanged()
        ear.answer?((48_000, 0))
        ear.play(80, for: 0.3)
        #expect(ear.players == ["player", "player"] && draw(6) != nil && leave.state == .given)
    }

    @Test func aSoundThatComesLateIsHeardAfterAll() {
        open()
        ear.play(80, 0, for: 1)
        draw(80)
        #expect(listener.isDeaf)
        ear.play(80, for: 0.3)
        #expect(draw(6) != nil && !listener.isDeaf && leave.state == .given)
    }

    @Test func aTapThatCannotStartLeavesTheBarsToThemselves() {
        listener.join(follower, player: "player")
        ear.answer?(nil)
        #expect(listener.isDeaf && draw() == nil)
    }

    @Test func inSilenceNobodyDrawsUntilTheMusicIsBack() async {
        open()
        ear.play(80, for: 0.3)
        draw(6)
        #expect(!listener.isQuiet)
        ear.play(80, 0, for: 0.5)
        draw(40)
        #expect(listener.isQuiet && follower.calls == 0)
        // What nobody can hear is no reason to begin again.
        ear.play(80, 0.0001, for: 0.1)
        #expect(listener.isQuiet)
        ear.play(80, for: 0.1)
        #expect(await until { follower.calls == 1 })
        #expect(!listener.isQuiet)
    }

    /// The new player may play already, and nobody else would tell the bars.
    @Test func anotherPlayerWakesBarsThatRest() {
        open()
        ear.play(80, for: 0.3)
        draw(6)
        ear.play(80, 0, for: 0.5)
        draw(40)
        #expect(listener.isQuiet)
        listener.join(follower, player: "another")
        #expect(!listener.isQuiet && follower.calls == 1)
    }

    /// The bars come to rest in it, but it is no silence: to call it one would wake them again with the next samples.
    @Test func aLongQuietNoteIsNoSilence() {
        open()
        ear.play(80, for: 0.3)
        draw(6)
        ear.play(80, 0.003, for: 1)
        draw(150)
        #expect(!listener.isQuiet && follower.calls == 0)
    }

    /// Wireless headphones still play what the tap has already left behind.
    @Test func itIsNotQuietBeforeTheLastNoteIsHeard() {
        leave.heard(true)
        open(delay: 0.4)
        ear.play(80, 0, for: 1)
        ear.play(80, for: 0.1)
        ear.play(80, 0, for: 0.2)
        draw(80)
        #expect(!listener.isQuiet)
    }

    /// Once it heard something, silence at the start of the next song is silence.
    @Test func withTheLeaveItWaitsForTheFirstNote() {
        leave.heard(true)
        open()
        #expect(draw() == .zero)
        ear.play(80, 0, for: 1)
        #expect(draw(80) == .zero && !listener.isDeaf && listener.isQuiet)
    }

    @Test func toAskItListensForAMomentAndNoLonger() async {
        listener.ask()
        #expect(ear.players == [nil])
        ear.answer?((48_000, 0))
        #expect(await until { ear.closes == 1 })
        #expect(!listener.isListening && leave.state == .unknown)
        // Nobody needs to be asked twice.
        leave.heard(true)
        listener.ask()
        #expect(ear.players.count == 1)
    }

    @Test func theTailKeepsTheNewestSecond() {
        let tail = SoundTail()
        var copy = [Float](repeating: -1, count: 4)
        #expect(!tail.hasHeard && !tail.copy(4, before: 0, to: &copy))
        // More than there is room for, so it goes round.
        tail.hear((0..<100_000).flatMap { (frame: Int) -> [Float] in [Float(frame), Float(frame) + 2] })
        #expect(tail.hasHeard && tail.copy(4, before: 10, to: &copy))
        #expect(copy == [99_987, 99_988, 99_989, 99_990])
        #expect(!tail.copy(4, before: 70_000, to: &copy))
    }
}
