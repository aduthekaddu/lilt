import Foundation
import Testing
@testable import LiltCore

/// Which lines of a file stay. A line that stays and is shown as changed could be a key in someone's settings.
@Suite("Comparing lines")
struct LineMatchTests {
    /// Two far lines change in a long file, and nothing between them does.
    @Test func farApartChangesShowOnlyThemselves() {
        let old = (0..<3000).map { "  \"KEY_\($0)\": \"sk-\($0)\"," }
        var new = old
        (new[3], new[2990]) = ("  \"model\": \"a\",", "  \"theme\": \"b\",")
        let lines = AgentDiff.lines(from: old, to: new, firstLine: 1)
        #expect(lines.filter { $0.kind != .context }.map(\.text) == [old[3], new[3], old[2990], new[2990]])
        #expect(lines.count == 3002 && lines.last?.number == 3000)
    }

    /// Lines that are there more than once give no place to cut, and count all the same.
    @Test func repeatedLinesStayToo() {
        let old = Array(repeating: ["}", "\"API_KEY\": \"sk-same\"", "{"], count: 700).flatMap { $0 }
        let new = ["first"] + old + ["last"]
        #expect(AgentDiff.lines(from: old, to: ["x"] + old.dropFirst() + ["y"], firstLine: nil).count { $0.kind != .context } == 3)
        #expect(AgentDiff.lines(from: old, to: new, firstLine: nil).filter { $0.kind != .context }.map(\.text) == ["first", "last"])
        let changed = AgentDiff.lines(from: ["a"] + old + ["b"], to: ["c"] + old.reversed() + ["d"], firstLine: nil).filter { $0.kind == .context }
        #expect(changed.count >= 700)
    }

    /// For random texts, with pieces of every size: both texts come out whole, in order, and only lines that are the same are paired.
    /// A piece that was not compared exactly has no line in common.
    @Test func anyTwoTextsComeOutWhole() {
        var rng = SplitMix64(seed: 7)
        for round in 0..<3000 {
            let letters = Int(rng.next() % 12) + 1
            func text() -> [Int] { (0..<Int(rng.next() % 40)).map { _ in Int(rng.next() % UInt64(letters)) } }
            let old = text(), new = round % 2 == 0 ? text() : old.flatMap { rng.next() % 5 == 0 ? [Int(rng.next() % 12)] : rng.next() % 9 == 0 ? [] : [$0] }
            let largest = Int(rng.next() % 60)
            let pairs = LineMatch.pairs(old, new, largestPiece: largest)
            #expect(zip(pairs, pairs.dropFirst()).allSatisfy { $0.old < $1.old && $0.new < $1.new } && pairs.allSatisfy { old[$0.old] == new[$0.new] })
            var start = (old: 0, new: 0)
            for pair in pairs + [(old.count, new.count)] {
                #expect(Set(old[start.old..<pair.old]).isDisjoint(with: new[start.new..<pair.new]), "\(old) \(new) \(largest)")
                start = (pair.old + 1, pair.new + 1)
            }
            // With room for all of it the comparison is exact.
            if round % 10 == 0 { #expect(LineMatch.pairs(old, new).count == (old.count + new.count - new.difference(from: old).count) / 2) }
        }
    }
}
