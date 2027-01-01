import Foundation
import Testing
@testable import LiltCore

@Suite("The tune of a turn")
struct AgentTuneTests {
    private static let kinds: [AgentWork] = [.read, .read, .search, .edit, .run, .edit, .browse, .delegate, .plan, .other]

    /// A made-up turn that is the same every time.
    private static func turn(_ calls: Int, failing: Double = 0, seed: UInt64 = 1, seconds: TimeInterval = 6) -> AgentRun {
        var state = seed &* 7919 &+ 13
        func roll() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(1 << 31)
        }
        return AgentRun((0..<calls).map { _ in
            let work = kinds[Int(roll() * Double(kinds.count))]
            return AgentRun.Beat(work, weight: 0.24 + 0.76 * roll(), isFailed: roll() < failing, time: seconds * (0.3 + 2 * roll()))
        })
    }

    private static let turns: [(run: AgentRun, ending: AgentRun.Ending)] = [1, 2, 3, 8, 9, 23, 64, 300].flatMap { calls in
        [(turn(calls, seed: UInt64(calls)), .done), (turn(calls, failing: 0.3, seed: UInt64(calls) + 1), .failed), (turn(calls, failing: 1.1), .stopped)]
    }

    @Test func aTurnOfAnyLengthIsAShortTuneWithEveryCallInOrder() throws {
        for (run, ending) in Self.turns {
            let tune = try #require(AgentTune(run, ending: ending))
            #expect(tune.bars.count == run.beats.count && tune.home >= 4 && tune.length > tune.home && tune.length <= 20)
            #expect(zip(tune.bars, tune.bars.dropFirst()).allSatisfy { $0.start < $1.start }, "\(run.calls) calls")
            #expect(tune.bars.allSatisfy { $0.start >= 0 && $0.start + $0.length <= tune.home + 0.001 && (0...1).contains($0.height) })
            #expect(tune.notes.allSatisfy { $0.start >= 0 && $0.length > 0 && $0.start < tune.length && (28...105).contains($0.pitch) && $0.velocity > 0 && $0.velocity <= 1 })
            // Each bar lights up with a note.
            #expect(tune.bars.allSatisfy { bar in tune.notes.contains { abs($0.start - bar.start) < 0.03 } })
        }
        #expect(AgentTune(AgentRun(), ending: .done) == nil)
    }

    @Test func theSameTurnIsTheSameTuneAndAnotherIsAnother() {
        #expect(AgentTune(Self.turn(20), ending: .done) == AgentTune(Self.turn(20), ending: .done))
        let openings = Set((1...30).compactMap { AgentTune(Self.turn(12, seed: $0), ending: .done).map { $0.notes.filter { $0.voice == .lead }.prefix(6).map(\.pitch) } })
        #expect(openings.count > 25)
    }

    /// All notes but those of a call that failed belong to the key, or to the one chord that is borrowed from the minor.
    @Test func everyNoteBelongsToTheKey() throws {
        for (run, ending) in Self.turns {
            let tune = try #require(AgentTune(run, ending: ending))
            let strange = tune.notes.filter { ![0, 2, 4, 5, 7, 8, 9, 11].contains((($0.pitch - tune.key) % 12 + 12) % 12) }
            #expect(strange.allSatisfy { note in tune.bars.contains { $0.isFailed && abs($0.start - note.start) < 0.03 } })
        }
    }

    /// What went wrong falls by a step to the next note once something works.
    @Test func aFailureLeansOnTheCallAfterIt() throws {
        var resolved = 0, all = 0
        for seed in 1...20 {
            let run = Self.turn(18, failing: 0.25, seed: UInt64(seed)), tune = try #require(AgentTune(run, ending: .done))
            func top(_ bar: AgentTune.Bar) -> Int? { tune.notes.filter { $0.voice == .lead && abs($0.start - bar.start) < 0.012 }.map(\.pitch).max() }
            for (bar, next) in zip(tune.bars, tune.bars.dropFirst()) where bar.isFailed && !next.isFailed {
                guard let high = top(bar), let low = top(next) else { continue }
                all += 1
                if (1...2).contains(high - low) { resolved += 1 }
            }
        }
        #expect(all > 30 && Double(resolved) > 0.95 * Double(all), "\(resolved) of \(all)")
    }

    @Test func aTurnThatEndsWellComesHomeAndOneThatFailedDoesNot() throws {
        for (run, _) in Self.turns {
            func last(_ ending: AgentRun.Ending) throws -> Int? {
                let tune = try #require(AgentTune(run, ending: ending))
                return tune.notes.last { $0.voice == .lead && $0.start >= tune.home }.map { ($0.pitch - tune.key + 120) % 12 }
            }
            #expect(try [0, 4, 7].contains(last(.done) ?? -1))
            #expect(try [2, 11].contains(last(.failed) ?? -1))
            #expect(try last(.stopped) == nil)
        }
    }

    @Test func aLongWaitIsAHeldBreath() throws {
        var beats = Self.turn(8).beats
        let even = try #require(AgentTune(AgentRun(beats), ending: .done))
        beats[4].time = 400
        let held = try #require(AgentTune(AgentRun(beats), ending: .done))
        #expect(held.bars[4].start - held.bars[3].start > 1.8 * (even.bars[4].start - even.bars[3].start))
    }

    @Test(arguments: [1.0, 10.0])
    func theLastChordFitsInTwentySeconds(gap: TimeInterval) throws {
        let run = AgentRun(Array(repeating: AgentRun.Beat(.run, weight: 0.5, time: gap), count: 41))
        let tune = try #require(AgentTune(run, ending: .done))
        #expect(tune.length <= 20)
        #expect(tune.notes.allSatisfy { $0.start + $0.length <= tune.length })
    }

    @Test func theLastTwoMeasuresCanStartBetweenCalls() throws {
        let gaps: [TimeInterval] = [1, 1, 1, 1, 60, 1, 1, 1, 1]
        let run = AgentRun(gaps.map { AgentRun.Beat(.run, weight: 0.5, time: $0) })
        let tune = try #require(AgentTune(run, ending: .done)), end = tune.lastBars
        #expect(abs(tune.length - end.length - 8 * tune.beat) < 0.001)
        #expect(end.bars[3].start < 0 && end.bars[4].start > 0)
        #expect(end.notes.first?.start == 0)
    }

    @Test func itsLastBarsAreShortAndEndTheSameWay() throws {
        for (run, _) in Self.turns where run.calls > 8 {
            let tune = try #require(AgentTune(run, ending: .done)), end = tune.lastBars
            #expect(end.home < 9 * tune.beat && end.home < tune.home)
            #expect(end.bars.count == tune.bars.count && end.bars.contains { $0.start >= 0 } && end.notes.allSatisfy { $0.start >= 0 })
            #expect(end.notes.last?.pitch == tune.notes.last?.pitch)
        }
        let short = try #require(AgentTune(Self.turn(3), ending: .done))
        #expect(short.lastBars == short)
    }

    // MARK: - What it is made from

    @Test func aLongTurnKeepsItsMixInLittleRoom() {
        let run = Self.turn(5000, failing: 0.1, seconds: 3)
        #expect(run.calls == 5000 && (32...AgentRun.maximumBeats).contains(run.beats.count))
        #expect((0.02...0.25).contains(Double(run.beats.count(where: \.isFailed)) / Double(run.beats.count)))
    }

    @Test func aWaitOnTheLastSkippedCallReachesTheNextBeat() {
        var beats = Array(repeating: AgentRun.Beat(.run, weight: 0.5, time: 1), count: 65)
        beats[63].time = 600
        let run = AgentRun(beats)
        #expect(run.beats.last?.time == 601)
        #expect(run.beats.reduce(0) { $0 + $1.time } == 664)
    }

    @Test func theOnlyFailureOfALongTurnIsHeard() {
        var beats = Self.turn(999).beats
        beats = (0..<999).map { _ in AgentRun.Beat(.read, weight: 0.24) }
        beats[701].isFailed = true
        #expect(AgentRun(beats).beats.count(where: \.isFailed) == 1)
    }

    /// Many quick calls and then long ones: the quick ones share one phrase, and it has only so many places.
    @Test(arguments: [0, 1, 2, 3])
    func quickCallsBeforeLongOnesAllFindAPlace(order: Int) throws {
        for (count, quick) in [(64, 33), (64, 40), (64, 60), (40, 38), (22, 21), (8, 7), (23, 22), (41, 40)] {
            var beats = (0..<count).map { AgentRun.Beat($0 % 3 == 0 ? .edit : .read, weight: 0.5, isFailed: $0 % 9 == 4, time: $0 < quick ? 1 : 4000) }
            if order == 1 { beats.reverse() }
            if order == 2 { beats = beats.enumerated().sorted { ($0.offset * 7 % count) < ($1.offset * 7 % count) }.map(\.element) }
            if order == 3 { beats = beats.map { var beat = $0; beat.time = 0; return beat } }
            let tune = try #require(AgentTune(AgentRun(beats), ending: .done))
            #expect(tune.bars.count == count && zip(tune.bars, tune.bars.dropFirst()).allSatisfy { $0.start < $1.start })
            #expect(tune.bars.allSatisfy { $0.start >= 0 && $0.start < tune.home })
        }
    }

    // MARK: - Its sound

    /// One note after another from every voice, so that a second of sound is enough.
    private static func scale(velocity: Double = 0.6) -> AgentTune {
        let notes = AgentTune.Voice.allCases.enumerated().map { AgentTune.Note(voice: $1, start: 0.05 + 0.12 * Double($0), length: 0.3, pitch: $1 == .bass ? 40 : 66, velocity: velocity) }
        return AgentTune(notes: notes, bars: [], beat: 0.6, home: 0.9, length: 1.8, ending: .done, key: 0)
    }

    @Test func theSoundIsStereoWithoutClicks() throws {
        let tune = Self.scale(), sound = try #require(TuneSynthesizer.render(tune))
        for side in [sound.left, sound.right] {
            #expect(side.count == Int(tune.length * 44_100) && side.contains { abs($0) > 0.05 })
            #expect(side.allSatisfy { abs($0) < 0.98 } && abs(side[0]) < 0.001 && abs(side[side.count - 1]) < 0.001)
            // A click is a corner: the slope changes at once.
            var corner: Float = 0
            for index in 2..<side.count { corner = max(corner, abs(side[index] - 2 * side[index - 1] + side[index - 2])) }
            #expect(corner < 0.12)
        }
        #expect(sound.left != sound.right)
    }

    @Test func aSoftTurnIsAsLoudAsAStrongOne() {
        func level(_ tune: AgentTune) -> Float {
            let left = TuneSynthesizer.render(tune)?.left ?? []
            var energy: Float = 0
            for sample in left { energy += sample * sample }
            return (energy / Float(left.count)).squareRoot()
        }
        let soft = level(Self.scale(velocity: 0.3)), strong = level(Self.scale(velocity: 0.9))
        #expect(strong < 1.5 * soft && soft < 1.5 * strong)
    }

    /// Someone pressed stop while the sound was still being made.
    @Test func aSoundThatNobodyWantsIsLeftUnfinished() {
        for looks in [0, 3, 12] {
            var left = looks
            #expect(TuneSynthesizer.wavData(for: Self.scale()) { left -= 1; return left >= 0 } == nil)
        }
    }

    @Test func theFileSaysWhatItHolds() throws {
        let data = try #require(TuneSynthesizer.wavData(for: Self.scale()))
        func number<T: FixedWidthInteger>(at place: Int, _ type: T.Type) -> Int { Int(data.subdata(in: place..<place + MemoryLayout<T>.size).withUnsafeBytes { $0.loadUnaligned(as: T.self).littleEndian }) }
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF" && number(at: 22, UInt16.self) == 2 && number(at: 32, UInt16.self) == 4)
        #expect(number(at: 28, UInt32.self) == 44_100 * 4 && number(at: 40, UInt32.self) == data.count - 44)
    }
}

@Suite("Playing the tune of a turn")
struct AgentPlaybackTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let one = AgentSessionKey(agent: .claude, id: "1"), two = AgentSessionKey(agent: .codex, id: "2")

    @discardableResult
    private func send(_ ledger: inout AgentLedger, _ key: AgentSessionKey, _ kind: AgentHookEvent.Kind, request: String? = nil, inFront: Bool = false, after seconds: TimeInterval = 0) -> [AgentLedgerEffect] {
        ledger.reduce(.hook(AgentHookEvent(key: key, folder: "/p/lilt", kind: kind), requestID: request, isInFront: inFront), now: t0 + seconds)
    }

    private func work(_ ledger: inout AgentLedger, _ key: AgentSessionKey, calls: Int = 5) {
        send(&ledger, key, .prompt("Go"))
        for index in 0..<calls {
            let call = AgentToolCall(id: "\(key.id)-\(index)", name: index % 2 == 0 ? "Read" : "Bash")
            send(&ledger, key, .toolStarted(call), after: Double(index) * 4)
            send(&ledger, key, .toolEnded(call, failed: index == 3), after: Double(index) * 4 + 3)
        }
    }

    /// A ledger with one finished turn.
    private func finished(_ rules: AgentTuneRules = AgentTuneRules()) -> AgentLedger {
        var ledger = AgentLedger()
        _ = ledger.reduce(.tuneRules(rules), now: t0)
        work(&ledger, one)
        send(&ledger, one, .finished("Done"), after: 30)
        return ledger
    }

    private func press(_ ledger: inout AgentLedger, _ action: AgentAction, after seconds: TimeInterval = 40) -> [AgentLedgerEffect] { ledger.reduce(.action(action.id), now: t0 + seconds) }
    private func played(_ effects: [AgentLedgerEffect]) -> AgentPlayback? { effects.lazy.compactMap { if case .play(let playback) = $0 { playback } else { nil } }.first }
    private var ask: AgentHookEvent.Kind { .asked(.permission(AgentToolCall(name: "Bash", subject: "ls", stage: .command(AgentCommand("ls"))), warning: nil), allow: .always) }

    @Test func aFinishedTurnIsHeardAndStopped() throws {
        var ledger = finished()
        #expect(ledger.board?.tuneAction?.id == AgentAction.play(one).id)
        let playback = try #require(played(press(&ledger, .play(one))))
        #expect(playback.agent == one && playback.tune.bars.count == 5 && playback.tune.bars.map(\.isFailed) == [false, false, false, true, false])
        #expect(ledger.board?.playback == playback && ledger.board?.tuneAction?.id == AgentAction.hush(one).id)
        // A second press on Play while it starts does nothing.
        #expect(played(press(&ledger, .play(one))) == nil)
        _ = ledger.reduce(.tuneStarted(playback.id, at: t0 + 41), now: t0 + 41)
        #expect(ledger.playback?.time(at: t0 + 44) == 3)
        #expect(press(&ledger, .hush(one)).contains(.hush) && ledger.board?.playback == nil)
    }

    @Test func theFooterIncludesTheLastChord() throws {
        var ledger = finished()
        let playback = try #require(played(press(&ledger, .play(one))))
        let seconds = Int(playback.tune.length.rounded())
        #expect(playback.words(for: 30, calls: 5) == "30s of work in \(seconds) seconds")
        #expect(playback.words(for: playback.tune.home + 1, calls: 5) == "5 calls")
    }

    @Test func theFooterCountsEveryCallInAShortTurn() throws {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt("Go"))
        for index in 0..<65 {
            send(&ledger, one, .toolEnded(AgentToolCall(id: "\(index)", name: "Bash"), failed: false), after: Double(index) / 10)
        }
        send(&ledger, one, .finished("Done"), after: 10)
        let playback = try #require(played(press(&ledger, .play(one))))
        let session = try #require(ledger.board?.front)
        #expect(playback.words(for: session.turnLength(at: t0 + 40), calls: session.run.calls) == "65 calls")
    }

    @Test func itIsOverWhenItsOwnSoundIs() throws {
        var ledger = finished()
        let first = try #require(played(press(&ledger, .play(one))))
        _ = press(&ledger, .hush(one))
        let second = try #require(played(press(&ledger, .play(one))))
        // The end of the first one is reported late.
        _ = ledger.reduce(.tuneEnded(first.id), now: t0 + 50)
        #expect(ledger.playback == second)
        #expect(!ledger.reduce(.tuneEnded(second.id), now: t0 + 60).contains(.hush) && ledger.playback == nil)
    }

    @Test func aTurnThatRunsOrDidNothingHasNoTune() {
        var ledger = AgentLedger()
        send(&ledger, one, .prompt("Go"))
        #expect(ledger.board?.tuneAction == nil)
        send(&ledger, one, .finished("Hello"), after: 2)
        #expect(ledger.board?.tuneAction == nil)
        work(&ledger, one)
        #expect(ledger.board?.tuneAction == nil && played(press(&ledger, .play(one))) == nil)
    }

    @Test func aQuestionFromAnyAgentStopsItAndHidesTheButton() {
        for asking in [one, two] {
            var ledger = finished()
            _ = press(&ledger, .play(one))
            let effects = send(&ledger, asking, ask, request: "r", after: 45)
            #expect(effects.contains(.hush) && effects.contains(.sound(.approval)))
            #expect(ledger.playback == nil && ledger.board?.tuneAction == nil && ledger.board?.front.request?.id == "r")
            #expect(played(press(&ledger, .play(one))) == nil)
        }
        var ledger = finished()
        _ = press(&ledger, .play(one))
        #expect(send(&ledger, two, .calling("Sign in"), after: 45).contains(.hush))
    }

    @Test func aFreshNoticeAfterTheTurnStopsItsTune() throws {
        var ledger = finished()
        _ = press(&ledger, .play(one))
        func notify(_ type: String) throws -> [AgentLedgerEffect] {
            let payload = ["hook_event_name": "Notification", "session_id": one.id, "notification_type": type, "message": "Sign in"]
            let event = try #require(AgentHookProtocol.parse(data: try JSONSerialization.data(withJSONObject: payload)))
            return ledger.reduce(.hook(event, requestID: nil, isInFront: false), now: t0 + 45)
        }
        let reminder = try notify("permission_prompt")
        #expect(!reminder.contains(.hush) && !reminder.contains(.sound(.approval)) && ledger.playback != nil)
        let request = try notify("agent_needs_input")
        #expect(request.contains(.hush) && request.contains(.sound(.approval)))
        #expect(ledger.playback == nil && ledger.board?.front.phase == .calling && ledger.board?.front.headline == "Sign in")
    }

    @Test func aNewTurnAnotherAgentInViewAndTheEndOfTheSessionStopIt() {
        let ends: [(inout AgentLedger) -> [AgentLedgerEffect]] = [
            { self.send(&$0, self.one, .prompt("More"), after: 45) },
            { self.send(&$0, self.one, .toolStarted(AgentToolCall(id: "x", name: "Read")), after: 45) },
            { self.send(&$0, self.one, .ended, after: 45) },
            { self.press(&$0, .focus(self.two)) },
            { self.press(&$0, .dismiss(self.one)) },
            { $0.reduce(.releaseAll, now: self.t0 + 45) },
            { $0.reduce(.tuneRules(AgentTuneRules(isOn: false)), now: self.t0 + 45) },
        ]
        for (index, end) in ends.enumerated() {
            var ledger = finished()
            send(&ledger, two, .started, after: 31)
            _ = press(&ledger, .play(one))
            #expect(ledger.playback != nil)
            #expect(end(&ledger).contains(.hush) && ledger.playback == nil, "way \(index)")
        }
    }

    @Test func anotherAgentWorksOnAndEndsWithoutAChimeOverIt() {
        var ledger = finished()
        work(&ledger, two)
        _ = press(&ledger, .play(one))
        #expect(!send(&ledger, two, .toolStarted(AgentToolCall(id: "y", name: "Bash")), after: 45).contains(.hush))
        let effects = send(&ledger, two, .finished("Done"), after: 46)
        #expect(!effects.contains(.hush) && !effects.contains(.sound(.agentDone)) && ledger.playback?.agent == one)
    }

    /// Listening is no choice of a session: the island follows the work again once the tune is over.
    @Test func afterwardsTheIslandFollowsTheWorkAgain() {
        let ends: [(inout AgentLedger) -> Void] = [
            { _ = $0.reduce(.tuneEnded($0.playback?.id ?? 0), now: self.t0 + 50) },
            { _ = self.press(&$0, .hush(self.one), after: 42) },
            { _ = $0.reduce(.tuneRules(AgentTuneRules(isOn: false)), now: self.t0 + 42) },
        ]
        for end in ends {
            var ledger = finished()
            _ = press(&ledger, .play(one))
            send(&ledger, two, .prompt("Go"), after: 41)
            #expect(ledger.board?.focus == one && ledger.playback != nil)
            end(&ledger)
            #expect(ledger.board?.focus == two && ledger.playback == nil)
        }
        var ledger = finished()
        _ = press(&ledger, .play(one))
        send(&ledger, two, .calling("Sign in"), after: 41)
        #expect(ledger.board?.focus == two)
        // One that the user chose stays, tune or not.
        ledger = finished()
        send(&ledger, two, .started, after: 31)
        _ = press(&ledger, .focus(two))
        _ = press(&ledger, .focus(one))
        _ = press(&ledger, .play(one))
        _ = press(&ledger, .hush(one), after: 41)
        send(&ledger, two, .prompt("Go"), after: 42)
        #expect(ledger.board?.focus == one)
    }

    @Test func aQuietSessionShowsOnTheClosedIslandWhileItPlays() {
        var ledger = finished()
        _ = ledger.reduce(.sweep, now: t0 + 30 + AgentLedger.newsLifetime)
        #expect(ledger.board?.showsWhenClosed == false)
        _ = press(&ledger, .play(one), after: 100)
        #expect(ledger.board?.showsWhenClosed == true)
        _ = press(&ledger, .hush(one), after: 101)
        #expect(ledger.board?.showsWhenClosed == false)
    }

    @Test func withSoundsOffNothingPlays() {
        var ledger = finished(AgentTuneRules(isOn: false, playsWhenDone: true))
        #expect(ledger.playback == nil && ledger.board?.tuneAction == nil && played(press(&ledger, .play(one))) == nil)
    }

    @Test func aTurnPlaysItsLastBarsByItselfOnlyWhenAskedTo() {
        for wanted in [false, true] {
            var ledger = AgentLedger()
            _ = ledger.reduce(.tuneRules(AgentTuneRules(playsWhenDone: wanted)), now: t0)
            work(&ledger, one)
            let effects = send(&ledger, one, .finished("Done"), after: 30)
            #expect((played(effects) != nil) == wanted && effects.contains(.sound(.agentDone)) == !wanted)
            // It stands in for the chime, and is no louder.
            #expect(played(effects)?.isAsked != true)
            _ = press(&ledger, .hush(one), after: 40)
            #expect(played(press(&ledger, .play(one)))?.isAsked == true)
        }
    }

    @Test func itKeepsTheChimeWhileOthersWorkAndStaysSilentWhereTheUserLooks() {
        var ledger = AgentLedger()
        _ = ledger.reduce(.tuneRules(AgentTuneRules(playsWhenDone: true)), now: t0)
        work(&ledger, one)
        work(&ledger, two)
        let effects = send(&ledger, one, .finished("Done"), after: 30)
        #expect(played(effects) == nil && effects.contains(.sound(.agentDone)))
        let seen = send(&ledger, two, .finished("Done"), inFront: true, after: 31)
        #expect(played(seen) == nil && !seen.contains(.sound(.agentDone)))
    }

    @Test func aStoppedTurnAndAFailedOneCanBeHeardToo() throws {
        for (kind, ending) in [(AgentHookEvent.Kind.interrupted, AgentRun.Ending.stopped), (.failed("No credit"), .failed)] {
            var ledger = AgentLedger()
            work(&ledger, one)
            send(&ledger, one, kind, after: 30)
            #expect(try #require(played(press(&ledger, .play(one)))).tune.ending == ending)
        }
    }

    @Test func helpersPlayASecondPart() throws {
        var ledger = AgentLedger()
        work(&ledger, one)
        var event = AgentHookEvent(key: one, kind: .toolEnded(AgentToolCall(id: "h", name: "Edit"), failed: false))
        event.isHelper = true
        _ = ledger.reduce(.hook(event, requestID: nil, isInFront: false), now: t0 + 20)
        send(&ledger, one, .finished("Done"), after: 30)
        let tune = try #require(played(press(&ledger, .play(one)))).tune
        #expect(tune.bars.map(\.isHelper) == [false, false, false, false, false, true] && tune.notes.contains { $0.voice == .second })
    }

    @Test func aHelpersCallThatTheUserCutOffIsStillTheHelpers() throws {
        var ledger = AgentLedger()
        work(&ledger, one)
        var event = AgentHookEvent(key: one, kind: .toolStarted(AgentToolCall(id: "h", name: "Bash")))
        event.isHelper = true
        _ = ledger.reduce(.hook(event, requestID: nil, isInFront: false), now: t0 + 20)
        send(&ledger, one, .interrupted, after: 30)
        #expect(try #require(played(press(&ledger, .play(one)))).tune.bars.last?.isHelper == true)
    }
}
