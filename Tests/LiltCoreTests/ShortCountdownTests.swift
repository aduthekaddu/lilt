import Foundation
import Testing
import LiltCore

struct ShortCountdownTests {
    @Test(arguments: [
        (0, "0:00"), (0.4, "0:01"), (59, "0:59"), (600, "10:00"), (601, "11m"), (3540, "59m"), (3541, "1h"),
        (3600, "1h"), (3601, "1h 1m"), (5400, "1h 30m"), (12 * 3600 + 900, "12h"), (-5, "0:00"),
    ] as [(TimeInterval, String)])
    func words(left: TimeInterval, words: String) {
        #expect(ShortCountdown.words(left: left) == words)
    }

    /// It wakes once a minute, then once a second, and each time there are new words.
    @Test func itChangesAtEveryMomentItNames() {
        let end = Date(timeIntervalSinceReferenceDate: 10_000)
        let changes = Array(ShortCountdown.changes(from: end - 3725.5, to: end))
        let words = changes.map { ShortCountdown.words(left: end.timeIntervalSince($0)) }
        #expect(words.prefix(3) == ["1h 3m", "1h 2m", "1h 1m"])
        #expect(words.suffix(2) == ["0:01", "0:00"])
        #expect(zip(words, words.dropFirst()).allSatisfy { $0 != $1 })
        #expect(changes.count < 670)
    }
}
