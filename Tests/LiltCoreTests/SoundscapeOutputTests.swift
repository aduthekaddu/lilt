import Foundation
import Testing
@testable import LiltCore

@Suite("Soundscape output")
struct SoundscapeOutputTests {
    /// Plays the part of the app: answers each start with what the Mac makes of it, and keeps what was planned.
    private struct Mac {
        var output = SoundscapeOutput()
        var canPlay = true
        var isRunning = false
        var planned: [(after: TimeInterval, number: Int)] = []

        mutating func send(_ event: SoundscapeOutput.Event) {
            for effect in output.reduce(event) {
                switch effect {
                case .start:
                    #expect(!isRunning, "A second engine was started.")
                    isRunning = canPlay
                    send(.started(canPlay))
                case .stop:
                    isRunning = false
                case .after(let seconds, let number):
                    planned.append((seconds, number))
                }
            }
        }

        /// The time of the plan made last is over.
        mutating func wait() throws { send(.due(try #require(planned.last).number)) }
    }

    @Test func theEngineRunsForTheSoundAndItsFade() throws {
        var mac = Mac()
        mac.send(.wanted(false))
        #expect(!mac.isRunning && mac.planned.isEmpty)
        mac.send(.wanted(true))
        #expect(mac.isRunning && mac.output.phase == .playing)
        mac.send(.wanted(false))
        #expect(mac.isRunning && mac.output.phase == .fading)
        #expect(try #require(mac.planned.last).after > SoundscapeMixer.fadeSeconds)
        try mac.wait()
        #expect(!mac.isRunning && mac.output.phase == .silent)
    }

    @Test func aBlockThatGoesOnDuringTheFadeKeepsItsEngine() throws {
        var mac = Mac()
        mac.send(.wanted(true))
        mac.send(.wanted(false))
        mac.send(.wanted(true))
        #expect(mac.output.phase == .playing)
        try mac.wait()
        #expect(mac.isRunning, "The stop of the earlier pause came too late.")
        mac.send(.wanted(true))
        #expect(mac.planned.count == 1)
    }

    /// Headphones that come and go: the engine fails while there is no output, and plays again by itself once there is.
    @Test func anEngineThatDoesNotStartIsTriedAgain() throws {
        var mac = Mac()
        mac.send(.wanted(true))
        mac.canPlay = false
        mac.send(.broke)
        #expect(!mac.isRunning && mac.output.phase == .waiting(SoundscapeOutput.firstRetry))
        for _ in 0..<10 { try mac.wait() }
        #expect(mac.planned.map(\.after).prefix(4) == [0.5, 1, 2, 4])
        #expect(mac.output.phase == .waiting(SoundscapeOutput.longestRetry))
        mac.canPlay = true
        try mac.wait()
        #expect(mac.isRunning && mac.output.phase == .playing)
        mac.canPlay = false
        mac.send(.broke)
        #expect(mac.output.phase == .waiting(SoundscapeOutput.firstRetry), "It starts over with short waits.")
    }

    @Test func nothingIsTriedOnceTheBlockIsOver() throws {
        var mac = Mac()
        mac.canPlay = false
        mac.send(.wanted(true))
        mac.send(.wanted(false))
        mac.canPlay = true
        try mac.wait()
        #expect(!mac.isRunning && mac.output.phase == .silent)
        #expect(mac.planned.count == 1)
    }

    @Test func twoChangesOfOutputInARowGiveOneEngine() {
        var mac = Mac()
        mac.send(.wanted(true))
        mac.send(.broke)
        mac.send(.broke)
        #expect(mac.isRunning && mac.output.phase == .playing)
        // During the fade out there is nothing left to play on the new output.
        mac.send(.wanted(false))
        mac.send(.broke)
        #expect(!mac.isRunning && mac.output.phase == .silent)
    }
}
