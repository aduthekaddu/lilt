import Foundation
import Testing
@testable import LiltCore

@Suite("Giving memory back")
struct IdleTrimTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    /// What it says at each of these seconds after the start.
    private func checks(_ idle: inout IdleTrim, _ seconds: TimeInterval...) -> [Bool] {
        seconds.map { idle.check(now: start + $0) }
    }

    @Test func onceTenMinutesAfterTheIslandClosed() {
        var idle = IdleTrim()
        idle.look(isOpen: true, now: start)
        #expect(idle.deadline == nil)
        idle.look(isOpen: false, now: start + 60)
        #expect(checks(&idle, 60 + 599, 60 + 600, 7200) == [false, true, false], "once is enough until it was used again")
    }

    @Test func otherChangesDoNotPutItOff() {
        var idle = IdleTrim()
        let changes = [0.0, 500].map { idle.look(isOpen: false, now: start + $0) }
        #expect(changes == [true, false])
        #expect(checks(&idle, 600) == [true])
    }

    @Test func openingItAgainStartsOver() {
        var idle = IdleTrim()
        idle.look(isOpen: false, now: start)
        idle.look(isOpen: true, now: start + 599)
        #expect(checks(&idle, 700) == [false])
        idle.look(isOpen: false, now: start + 800)
        #expect(checks(&idle, 1000, 1400) == [false, true])
    }

    @Test func coversOnScreenStay() {
        var kept = ArtworkRetention()
        for id in ["a", "b", "c"] { _ = kept.stored(id, protecting: []) }
        let gone = kept.clear(protecting: ["b"])
        #expect(gone == ["a", "c"])
        #expect(kept.order == ["b"])
    }

    @Test func noThumbnailStays() {
        var cache = ThumbnailCache<String>()
        let key = ThumbnailKey(path: "/a.png", side: 40, scale: 2)
        cache.store("a", for: key, modified: nil, bytes: 100)
        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.bytes == 0)
        #expect(cache.peek(key) == nil)
    }
}
