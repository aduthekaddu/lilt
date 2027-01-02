import Foundation
import LiltletKit
import Testing
@testable import LiltCore

@Suite("When a Liltlet runs")
struct LiltletLedgerTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let card = LiltletCard(title: "Tea", body: [.buttons([LiltletButton("Add", id: "add")]), .input(LiltletInput(id: "name", placeholder: "Name"))])

    /// A ledger with a clock that a test moves.
    private struct Run {
        var ledger = LiltletLedger(LiltletManifest(id: "tea", name: "Tea", detail: "Counts cups", run: ["tea"], access: LiltletAccess(stays: true)))
        var now = LiltletLedgerTests.start

        mutating func send(_ event: LiltletLedger.Event, after seconds: Double = 0) -> [LiltletLedger.Effect] {
            now += seconds
            return ledger.reduce(event, now: now)
        }

        /// Its page is open and its first card has come.
        static var open: Run {
            var run = Run()
            _ = run.send(.shown(true))
            _ = run.send(.said(.card(LiltletLedgerTests.card)), after: 0.1)
            run.now += 1
            return run
        }
    }

    @Test func itRunsWhileItsPageIsOpenAndNotOtherwise() {
        var run = Run()
        #expect(!run.ledger.isRunning)
        #expect(run.send(.shown(true)) == [.start(.open), .wake(run.now + LiltletLedger.startsWithin)])
        #expect(run.ledger.page.status == .starting)
        #expect(run.send(.said(.card(Self.card)), after: 0.1) == [.wake(nil)])
        #expect(run.ledger.page.status == .ready && run.ledger.page.card == Self.card)
        #expect(run.send(.shown(false)) == [.tell(.close), .wake(run.now + 3)])
        #expect(run.send(.woke, after: 3) == [.end, .wake(nil)])
        #expect(run.send(.ended(.signaled(15), lastWords: nil)) == [])
        #expect(!run.ledger.isRunning)
        #expect(run.ledger.page.status == .ready && run.ledger.page.card == Self.card, "Ending it is no failure, and its card is there when the page opens again")
    }

    @Test func aPageThatOpensAgainInTimeKeepsTheProgram() {
        var run = Run.open
        _ = run.send(.shown(false))
        #expect(run.send(.shown(true), after: 1) == [.tell(.open), .wake(nil)])
        #expect(run.send(.woke, after: 10) == [])
        #expect(run.ledger.isRunning)
    }

    @Test func aPageThatOpensWhileTheProgramEndsStartsItAgain() {
        var run = Run.open
        _ = run.send(.shown(false))
        _ = run.send(.woke, after: 3)
        #expect(run.send(.shown(true)) == [])
        #expect(run.send(.ended(.signaled(15), lastWords: nil)) == [.start(.open), .wake(run.now + LiltletLedger.startsWithin)])
        // Closed once more before it had ended: nothing starts.
        run = Run.open
        _ = run.send(.shown(false))
        _ = run.send(.woke, after: 3)
        _ = run.send(.shown(true))
        _ = run.send(.shown(false))
        #expect(run.send(.ended(.exited(0), lastWords: nil)) == [])
    }

    @Test func aPressReachesItAndWaitsForTheAnswer() {
        var run = Run.open
        #expect(run.send(.pressed(.press("add"))) == [.tell(.press("add")), .wake(run.now + 10)])
        #expect(run.ledger.page.waiting == .target(.press("add")))
        #expect(run.send(.pressed(.press("add"))) == [], "One press at a time")
        #expect(run.send(.said(.card(Self.card)), after: 1) == [.wake(nil)])
        #expect(run.ledger.page.waiting == nil)
        #expect(run.send(.pressed(.press("gone"))) == [], "No such button on the card")
        #expect(run.send(.submitted("other", text: "x")) == [], "No such field on the card")
    }

    @Test func aPressMeantForTheButtonBeforeDoesNothing() {
        var run = Run.open
        let other = LiltletCard(title: "Sure?", body: [.buttons([LiltletButton("Delete", id: "delete"), LiltletButton("Add", id: "add")])])
        _ = run.send(.said(.card(other)))
        #expect(run.send(.pressed(.press("delete")), after: 0.1) == [])
        #expect(run.send(.pressed(.press("add")), after: 0) == [.tell(.press("add")), .wake(run.now + 10)], "This one was there before")
        run = Run.open
        _ = run.send(.said(.card(other)))
        #expect(run.send(.pressed(.press("delete")), after: 0.4) == [.tell(.press("delete")), .wake(run.now + 10)])
    }

    @Test func liltItselfOpensLinksAndCopies() {
        var run = Run.open
        _ = run.send(.said(.card(LiltletCard(title: "Links", body: [.rows([LiltletRow(title: "A", target: .link("https://example.com")), LiltletRow(title: "B", target: .copy("b"))])]))))
        run.now += 1
        #expect(run.send(.pressed(.link("https://example.com"))) == [.open("https://example.com")])
        #expect(run.send(.pressed(.copy("b"))) == [.copy("b")])
        #expect(run.send(.pressed(.link("https://evil.example"))) == [], "Only what the card shows")
    }

    @Test func aRefusedLineStaysWithItsReason() {
        var run = Run.open
        #expect(run.send(.submitted("name", text: "Atlantis")) == [.tell(.submit("name", text: "Atlantis")), .wake(run.now + 10)])
        _ = run.send(.said(.refuse("No such city")))
        #expect(run.ledger.page.refusal == .init(input: "name", reason: "No such city", count: 1))
        _ = run.send(.submitted("name", text: "Lemuria"))
        #expect(run.ledger.page.refusal == nil)
        _ = run.send(.said(.refuse("No such city")))
        #expect(run.ledger.page.refusal != nil)
        _ = run.send(.said(.card(Self.card)))
        #expect(run.ledger.page.refusal == nil)
    }

    @Test func aProgramThatHangsIsStoppedAndSaysSo() {
        var run = Run()
        _ = run.send(.shown(true))
        #expect(run.send(.woke, after: LiltletLedger.startsWithin) == [.end, .wake(nil)] || run.ledger.page.status == .failed(.silent))
        #expect(run.ledger.page.status == .failed(.silent))
        run = Run.open
        _ = run.send(.pressed(.press("add")))
        #expect(run.send(.woke, after: 9) == [], "Not yet")
        #expect(run.send(.woke, after: 1) == [.end, .wake(nil)])
        #expect(run.ledger.page.status == .failed(.silent) && run.ledger.page.card == Self.card)
        // What it says after all comes too late.
        _ = run.send(.said(.card(LiltletCard(title: "Late"))))
        #expect(run.ledger.page.card == Self.card)
        #expect(run.send(.ended(.signaled(9), lastWords: nil)) == [])
        #expect(run.ledger.page.status == .failed(.silent), "The reason stays the first one")
    }

    @Test func aCrashMarksOnlyItsCardAndThreeStopTheTries() {
        var run = Run.open
        #expect(run.send(.ended(.signaled(11), lastWords: "boom")) == [])
        #expect(run.ledger.page.status == .failed(.crashed(.signaled(11), lastWords: "boom")))
        #expect(run.ledger.page.card == Self.card)
        #expect(run.send(.pressed(.press("add"))) == [])
        for _ in 0..<2 {
            _ = run.send(.shown(false))
            #expect(run.send(.shown(true)) == [.start(.open), .wake(run.now + LiltletLedger.startsWithin)], "The next look tries again")
            _ = run.send(.ended(.exited(1), lastWords: nil))
        }
        _ = run.send(.shown(false))
        #expect(run.send(.shown(true)) == [], "Three in a row are enough")
        #expect(run.send(.tryAgain) == [.start(.open), .wake(run.now + LiltletLedger.startsWithin)])
    }

    /// The third failure stops the program, and a look at its page before it has ended is no way around that.
    @Test func alsoALookWhileItEndsTriesNoFourthTime() {
        var run = Run.open
        for _ in 0..<2 {
            #expect(run.send(.broke(.tooMuch)).first == .end)
            _ = run.send(.shown(false))
            _ = run.send(.shown(true))
            #expect(run.send(.ended(.signaled(9), lastWords: nil)).first == .start(.open))
        }
        _ = run.send(.broke(.tooMuch))
        _ = run.send(.shown(false))
        _ = run.send(.shown(true))
        #expect(run.send(.ended(.signaled(9), lastWords: nil)) == [])
        #expect(run.ledger.page.status == .failed(.tooMuch))
    }

    @Test func aScriptThatShowsItsCardAndEndsIsFine() {
        var run = Run.open
        #expect(run.send(.ended(.exited(0), lastWords: nil)) == [])
        #expect(run.ledger.page.status == .ready)
        #expect(!run.ledger.isRunning)
        #expect(run.send(.pressed(.press("add"))) == [.start(.press("add")), .wake(run.now + 10)], "It starts again for the press")
        #expect(run.ledger.page.status == .ready && run.ledger.page.waiting != nil)
        #expect(run.send(.ended(.exited(0), lastWords: nil)) == [.wake(nil)])
        #expect(run.ledger.page.status == .ready && run.ledger.page.waiting == nil, "It did something and had nothing new to show")
        var silent = Run()
        _ = silent.send(.shown(true))
        _ = silent.send(.ended(.exited(0), lastWords: nil))
        #expect(silent.ledger.page.status == .failed(.showedNothing))
    }

    @Test func aLiveOneGoesOnAfterItsPageIsClosed() {
        var run = Run.open
        var live = Self.card
        live.live = LiltletLive(text: "3m", progress: 0.2)
        _ = run.send(.said(.card(live)))
        #expect(run.send(.shown(false)) == [.tell(.close)])
        #expect(run.send(.woke, after: 100) == [])
        #expect(run.ledger.page.live != nil)
        // It is done, so it may leave.
        #expect(run.send(.said(.card(Self.card))) == [.wake(run.now + 3)])
        #expect(run.send(.woke, after: 3) == [.end, .wake(nil)])
        // One that crashes has nothing live left.
        run = Run.open
        _ = run.send(.said(.card(live)))
        _ = run.send(.shown(false))
        _ = run.send(.ended(.signaled(6), lastWords: nil))
        #expect(run.ledger.page.live == nil && run.ledger.page.card?.live == nil)
    }

    @Test func turningItOffStopsItAndForgetsItsCard() {
        var run = Run.open
        #expect(run.send(.stop) == [.end])
        #expect(run.ledger.page.card == nil)
        #expect(run.send(.ended(.signaled(15), lastWords: nil)) == [])
        #expect(!run.ledger.isRunning)
        #expect(run.send(.stop) == [])
    }
}

@Suite("How fast a Liltlet may write")
struct LiltletStreamTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func linesComeWholeHoweverTheyAreCut() {
        var stream = LiltletStream()
        #expect(stream.take(Data("{\"a\"".utf8), now: Self.start).lines.isEmpty)
        let (lines, next) = stream.take(Data(":1}\n\r\n{}\n{".utf8), now: Self.start)
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}", "{}"])
        #expect(next == .readOn)
    }

    @Test func aLineWithoutAnEndIsRefused() {
        var stream = LiltletStream()
        #expect(stream.take(Data(repeating: 0x61, count: 60_000), now: Self.start).next == .readOn)
        guard case .fail(.unreadable) = stream.take(Data(repeating: 0x61, count: 10_000), now: Self.start).next else { Issue.record("It went on"); return }
    }

    @Test func aFloodIsHeldBackAndThenRefused() {
        var stream = LiltletStream(), now = Self.start, read = 0, pauses = 0
        while true {
            let (lines, next) = stream.take(Data("{}\n{}\n{}\n{}\n".utf8), now: now)
            read += lines.count
            switch next {
            case .readOn: continue
            case .pause(let seconds):
                pauses += 1
                now += seconds
                continue
            case .fail(let failure): #expect(failure == .tooMuch)
            }
            break
        }
        #expect(pauses > 10)
        #expect(now.timeIntervalSince(Self.start) > 8)
        #expect(read < 160, "Read \(read) lines in eight seconds")
    }

    @Test func aCardTenTimesASecondIsFine() {
        var stream = LiltletStream(), now = Self.start
        for _ in 0..<600 {
            #expect(stream.take(Data("{}\n".utf8), now: now).next == .readOn)
            now += 0.1
        }
    }
}
