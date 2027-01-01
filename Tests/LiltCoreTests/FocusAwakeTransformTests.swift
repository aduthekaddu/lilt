import Foundation
import Testing
@testable import LiltCore

@Suite("Focus Studio, Stay Awake, and file transform planning")
struct FocusAwakeTransformTests {
    private let baseTime = Date(timeIntervalSinceReferenceDate: 2_000_000)

    // MARK: - KeepAwakeLedger

    @Test func keepAwakeStartsExtendsExpiresAndReleasesAssertion() {
        var ledger = KeepAwakeLedger()

        // Toggle on starts a 1h session, acquires assertion, publishes activity, and schedules wake.
        let startEffects = ledger.reduce(.toggle(defaultDuration: KeepAwakeLedger.defaultDuration), now: baseTime)
        #expect(ledger.state.isActive)
        #expect(ledger.state.endsAt == baseTime.addingTimeInterval(3600))
        #expect(startEffects.contains(.hold(for: 3600)))
        #expect(startEffects.contains(.wake(at: baseTime.addingTimeInterval(3600))))
        #expect(startEffects.contains(where: {
            if case .publish(let activity, let alert) = $0 {
                return activity.id == KeepAwakeLedger.activityID && alert
            }
            return false
        }))

        // Extending adds 30 minutes, and macOS hears of the new end too.
        let extendEffects = ledger.reduce(.extend(by: 1800), now: baseTime.addingTimeInterval(600))
        #expect(extendEffects.contains(.hold(for: 4800)))
        #expect(ledger.state.endsAt == baseTime.addingTimeInterval(5400))
        #expect(extendEffects.contains(.wake(at: baseTime.addingTimeInterval(5400))))

        // Natural expiry releases assertion, ends activity, clears wake, and chimes.
        let expireEffects = ledger.reduce(.checkClock, now: baseTime.addingTimeInterval(5401))
        #expect(!ledger.state.isActive)
        #expect(expireEffects.contains(.release))
        #expect(expireEffects.contains(.end(KeepAwakeLedger.activityID)))
        #expect(expireEffects.contains(.wake(at: nil)))
        #expect(expireEffects.contains(.chime))
    }

    @Test func keepAwakeIndefiniteSchedulesNoWakeAndStopsCleanly() {
        var ledger = KeepAwakeLedger()
        let startEffects = ledger.reduce(.start(duration: nil), now: baseTime)
        #expect(ledger.state.isActive)
        #expect(ledger.state.endsAt == nil)
        #expect(startEffects.contains(.hold(for: nil)))
        #expect(!startEffects.contains(where: {
            if case .wake(let date) = $0 { return date != nil }
            return false
        }))
        // Indefinite mode offers only "Turn Off" (no "+30m" action).
        let activity = startEffects.compactMap { effect -> Activity? in
            if case .publish(let a, _) = effect { return a }
            return nil
        }.first
        #expect(activity?.actions.map(\.id) == [KeepAwakeLedger.stopActionID])

        let stopEffects = ledger.reduce(.stop, now: baseTime.addingTimeInterval(120))
        #expect(!ledger.state.isActive)
        #expect(stopEffects.contains(.release))
        #expect(stopEffects.contains(.end(KeepAwakeLedger.activityID)))
        #expect(!stopEffects.contains(.chime))
    }

    /// Fifteen minutes are fifteen minutes, whatever the clock says at the end of them.
    @Test(arguments: [-3600.0, 3600]) func keepAwakeLastsAsLongAsAskedWhenTheClockIsSet(by change: TimeInterval) {
        var ledger = KeepAwakeLedger()
        _ = ledger.reduce(.start(duration: 900), now: baseTime)
        let changed = baseTime.addingTimeInterval(300 + change)
        let effects = ledger.reduce(.clockMoved(by: change), now: changed)
        #expect(ledger.state.endsAt == changed.addingTimeInterval(600))
        #expect(effects.contains(.wake(at: changed.addingTimeInterval(600))))
        _ = ledger.reduce(.checkClock, now: changed.addingTimeInterval(599))
        #expect(ledger.state.isActive)
        _ = ledger.reduce(.checkClock, now: changed.addingTimeInterval(600))
        #expect(!ledger.state.isActive)
    }

    // MARK: - Focus Studio & Custom Timer Shorthand

    @Test func focusSessionCyclesThroughShortAndLongBreaks() {
        var session = FocusSession()
        #expect(session.kind == .focus)
        #expect(session.cycleBadge == "Block 1/4")
        #expect(session.nextActionTitle == "Start 5m Break")

        for block in 1...3 {
            let brk = session.next()
            #expect(brk.kind == .shortBreak)
            #expect(brk.completedFocusBlocks == block)
            #expect(brk.nextActionTitle == "Next Focus")
            session = brk.next()
            #expect(session.kind == .focus)
        }

        // 4th completed focus block earns a 15-minute long break.
        #expect(session.cycleBadge == "Block 4/4")
        let longBreak = session.next()
        #expect(longBreak.kind == .longBreak)
        #expect(longBreak.completedFocusBlocks == 4)
        #expect(longBreak.duration == FocusSession.defaultLongBreakDuration)
        #expect(session.nextActionTitle == "Start 15m Break")
    }

    @Test func timerLedgerRunsFocusCycleAndRoundTripsSavedPropertyList() throws {
        var ledger = TimerLedger()
        let firstID = try #require(ledger.nextID)
        let session = FocusSession(kind: .focus, completedFocusBlocks: 0, focusDuration: 600, shortBreakDuration: 180, longBreakDuration: 900)

        let startEffects = ledger.reduce(.startFocus(session), now: baseTime)
        let savedList = startEffects.compactMap { effect -> [SavedTimer]? in
            if case .save(let list) = effect { return list }
            return nil
        }.first
        let saved = try #require(savedList?.first)
        #expect(saved.focus == session)

        // Property list round-trip preserves FocusSession metadata AND remains backward-compatible.
        let reloaded = try #require(SavedTimer(propertyList: saved.propertyList))
        #expect(reloaded == saved)

        // Finish focus block, then advance directly to the Short Break.
        _ = ledger.reduce(.checkClock, now: baseTime.addingTimeInterval(601))
        let nextID = try #require(ledger.nextID)
        let advanceEffects = ledger.reduce(.advanceFocus(firstID), now: baseTime.addingTimeInterval(602))
        #expect(advanceEffects.contains(.end(firstID)))
        let nextActivity = advanceEffects.compactMap { effect -> Activity? in
            if case .publish(let a, _) = effect { return a }
            return nil
        }.first
        #expect(nextActivity?.id == nextID)
        if case .timer(let content)? = nextActivity?.content {
            #expect(content.label == "Short Break")
            #expect(content.duration == 180)
            #expect(content.focus?.kind == .shortBreak)
            #expect(content.focus?.completedFocusBlocks == 1)
        } else {
            Issue.record("Expected short break timer after advancing finished focus block")
        }
    }

    @Test func advanceFocusRetainsFinishedSessionWhenTimerLimitIsReached() throws {
        var ledger = TimerLedger()
        let focusID = try #require(ledger.nextID)
        let session = FocusSession(kind: .focus, completedFocusBlocks: 2, focusDuration: 300, shortBreakDuration: 60)
        _ = ledger.reduce(.startFocus(session), now: baseTime)
        // Finish the focus block so its active slot frees up.
        _ = ledger.reduce(.checkClock, now: baseTime.addingTimeInterval(301))

        // Fill all 8 active timer slots while the finished focus timer lingers.
        for i in 1...TimerLedger.maximumTimers {
            _ = ledger.reduce(.start(duration: 600, label: "Work \(i)"), now: baseTime.addingTimeInterval(302))
        }
        #expect(ledger.nextID == nil)

        // Advancing must not remove or lose the finished focus session while no slot is free.
        let blocked = ledger.reduce(.advanceFocus(focusID), now: baseTime.addingTimeInterval(303))
        #expect(!blocked.contains(.end(focusID)))
        #expect(ledger.ids.contains(focusID))
    }

    @Test func customTimerInputParsesShorthandDurationsAndLabels() {
        let tea = CustomTimerInput.parse("15m tea")
        #expect(tea?.duration == 900 && tea?.label == "tea")

        let bare = CustomTimerInput.parse("12")
        #expect(bare?.duration == 720 && bare?.label == "12 min")

        let combo = CustomTimerInput.parse("1h30m Roast veggies")
        #expect(combo?.duration == 5400 && combo?.label == "Roast veggies")

        let seconds = CustomTimerInput.parse("45s")
        #expect(seconds?.duration == 45 && seconds?.label == "45s")

        #expect(CustomTimerInput.parse("") == nil)
        #expect(CustomTimerInput.parse("0m") == nil)
        #expect(CustomTimerInput.parse("99h") == nil)
        #expect(CustomTimerInput.parse("nonsense") == nil)
    }

    @Test(arguments: [
        ("15 min tea", 900, "tea"), ("15min tea", 900, "tea"), ("tea 15m", 900, "tea"), ("Green tea 15 minutes", 900, "Green tea"),
        ("1 hour nap", 3600, "nap"), ("90 sec", 90, "90s"), ("1.5h", 5400, "90 min"), ("tea 15", 900, "tea"),
        // The length comes first when both ends could be one.
        ("10 chapter 12", 600, "chapter 12"),
        ("tea 1h 30m", 5400, "tea"), ("1h 30m tea", 5400, "tea"), ("1 hour 30 minutes bread", 5400, "bread"),
        ("bread 1 hour and 30 min", 5400, "bread"), ("2m 30s", 150, "150s"),
    ])
    func aTimerIsUnderstoodTheWayPeopleWriteIt(typed: String, seconds: Double, label: String) {
        let timer = CustomTimerInput.parse(typed)
        #expect(timer?.duration == seconds)
        #expect(timer?.label == label)
    }

    @Test(arguments: ["min tea", "tea", "0 min", "-5 min", "25 hours", "tea 99h", "nan", "inf min"])
    func whatIsNoLengthStartsNoTimer(typed: String) { #expect(CustomTimerInput.parse(typed) == nil) }

    // MARK: - FileTransformPlan & CLI

    /// Beside an open page only the title shows.
    @Test func theTitleSaysThatAFileIsAnimated() {
        func title(_ names: [String], _ refusals: [FileTransformRefusal]) -> String { FileTransformPlan.refusal(.optimizeImage, of: names, because: refusals).title }
        #expect(title(["ball.gif"], [.animated]) == "ball.gif is animated")
        #expect(title(["a.gif", "b.gif"], [.animated, .animated]) == "2 files are animated")
        #expect(title(["a.gif", "torn.png"], [.animated, .failed]) == "1 file is animated")
        #expect(title(["torn.png"], [.failed]) == "Couldn't optimize torn.png")
    }

    @Test func fileTransformPlanSelectsActionsNamingAndSavings() {
        #expect(FileTransformPlan.availableTransforms(for: ["photo.png"]) == [.removeBackground, .copyText, .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata, .mergePDF, .compress])
        // A GIF of one frame is a picture like any other.
        #expect(FileTransformPlan.availableTransforms(for: ["still.gif"]) == FileTransformPlan.availableTransforms(for: ["photo.png"]))
        #expect(FileTransformPlan.availableTransforms(for: ["a.pdf", "b.pdf"]) == [.copyText, .mergePDF, .compress])
        #expect(FileTransformPlan.availableTransforms(for: ["cover.png", "doc.pdf"]) == [.copyText, .mergePDF, .compress])
        #expect(FileTransformPlan.availableTransforms(for: ["bundle.zip"]) == [.extractArchive])
        #expect(FileTransformPlan.availableTransforms(for: ["notes.txt"]) == [.compress])
        #expect(FileTransformPlan.shouldExtractArchive(for: ["archive.ZIP"]))
        #expect(!FileTransformPlan.shouldExtractArchive(for: ["a.zip", "b.zip"]))

        #expect(FileTransformPlan.outputFilename(for: .optimizeImage, inputs: ["hero.png"], prefersPNGForOptimize: false) == "hero-optimized.jpg")
        #expect(FileTransformPlan.outputFilename(for: .optimizeImage, inputs: ["logo.png"], prefersPNGForOptimize: true) == "logo-optimized.png")
        #expect(FileTransformPlan.outputFilename(for: .mergePDF, inputs: ["a.pdf", "b.pdf"]) == "Merged.pdf")
        #expect(FileTransformPlan.outputFilename(for: .extractArchive, inputs: ["release.zip"]) == "release")

        #expect(FileTransformPlan.savingsSummary(originalBytes: 1_000_000, outputBytes: 420_000) == "Saved 58%")
        #expect(FileTransformPlan.savingsSummary(originalBytes: 1_000, outputBytes: 1_200) == "Optimized")
    }

    @Test func cliParsesAwakeCommandVariants() throws {
        let lookup: () -> LiltLookup = { .known([101]) }
        let cases: [([String], String)] = [
            (["awake"], "awake"),
            (["awake", "off"], "awake:off"),
            (["awake", "indefinite"], "awake:indefinite"),
            (["awake", "30m"], "awake:1800"),
        ]
        for (args, expected) in cases {
            var sent: [LiltCommand.Delivery] = []
            _ = try LiltCommand.run(positional: args, options: [:], target: nil, lookup: lookup, now: baseTime, usage: "u") { d, _ in
                sent.append(d)
                return .accepted()
            }
            #expect(sent.first?.object == expected)
        }
        #expect(throws: LiltCommand.Refusal.self) {
            _ = try LiltCommand.run(positional: ["awake", "bogus"], options: [:], target: nil, lookup: lookup, now: baseTime, usage: "u") { _, _ in .accepted() }
        }
    }
}
