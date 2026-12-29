import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The welcome of the first launch against the real island model and views. Nothing is ordered front.
@Suite("Welcome on the island", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct WelcomeSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let host: ActivityHost
    private let welcome = WelcomeSource()

    init() {
        controller.watchClicks = { _ in nil }
        host = ActivityHost(controller: controller)
        welcome.start(host)
    }

    private var presentation: Presentation { controller.state.presentation }
    private var peeking: ActivityID? {
        if case .peek(let activity, _) = presentation { activity.id } else { nil }
    }
    private var title: String? {
        if case .generic(let content) = controller.model.activities[WelcomeStep.activityID]?.content { content.title } else { nil }
    }

    private func send(_ events: IslandEvent...) { events.forEach(controller.send) }

    /// As the app hands on a press on Skip.
    private func pressSkip() {
        guard let target = ActivityActionRouting.resolve(activity: WelcomeStep.activityID, action: WelcomeStep.skip.id,
                                                         in: controller.model.activities) else { return }
        welcome.perform(target.action.id, on: target.activity)
    }

    /// As a file dropped on the island arrives: on the shelf, then to the welcome, then to the island.
    private func dropFile() {
        send(.dragEntered)
        host.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                             content: .shelf(ShelfContent(items: [ShelfItem(path: "/tmp/a.txt", name: "a.txt", isDirectory: false)])),
                             startedAt: Date()))
        welcome.send(.fileLanded)
        send(.dropped, .dragEnded)
        #expect(controller.model.expansion.page == .activity(IslandModel.shelfID))
        send(.command(.collapse))
    }

    /// As the app keeps, over launches, whether the note about a folder to leave was said.
    private func saveWhatIsSaid(in defaults: MemoryDefaults) {
        let preferences = Preferences(defaults: defaults), place = "/Users/ada/Downloads"
        welcome.asksToMove = { !preferences.saidToLeave(place) }
        welcome.saidToMove = { preferences.storeSaidToLeave(place) }
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func expectNothingLeft(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(welcome.step == nil, sourceLocation: sourceLocation)
        #expect(!welcome.isWaiting, sourceLocation: sourceLocation)
        #expect(controller.onFollow == nil, sourceLocation: sourceLocation)
        #expect(controller.model.activities.isEmpty, sourceLocation: sourceLocation)
        // The shape's last spring settles, and then nothing is scheduled at all.
        try await until { controller.pendingWork == 0 }
        #expect(controller.pendingWork == 0, sourceLocation: sourceLocation)
        #expect(presentation == .dormant, sourceLocation: sourceLocation)
    }

    @Test func eachStepIsConfirmedByDoingItAndThenTheIslandIsAsBefore() async throws {
        welcome.shortcut = { "⌃⌥L" }
        welcome.timeLimit = { $0 == .farewell ? 0.05 : 60 }
        welcome.show()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title?.hasPrefix("Rest the pointer here") == true)

        // Passing over it is not resting on it.
        send(.pointerEntered)
        #expect(title?.hasPrefix("Rest the pointer here") == true)
        send(.pointerRested)
        #expect(presentation.kind == .expanded)
        #expect(title?.contains("drop a file here") == true)

        // The next step comes out once the island has closed.
        send(.command(.collapse), .pointerExited)
        #expect(peeking == WelcomeStep.activityID)

        dropFile()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title == "Press ⌃⌥L")

        send(.shortcut)
        welcome.send(.shortcutPressed)
        #expect(title == "You’re all set")
        send(.shortcut)
        // Read on the open page, so it does not pop up again.
        #expect(presentation.kind == .compact)
        try await until { welcome.step == nil }
        host.end(IslandModel.shelfID)
        try await expectNothingLeft()
    }

    @Test func afterTheLastStepIsDoneElsewhereTheFarewellPeeks() {
        defer { welcome.stop() }
        welcome.show()
        dropFile()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title == "You’re all set")
    }

    @Test func skipEndsItAtOnce() async throws {
        welcome.show()
        pressSkip()
        try await expectNothingLeft()
    }

    @Test func closingItsPageEndsIt() async throws {
        welcome.show()
        send(.command(.expand))
        welcome.dismiss(WelcomeStep.activityID)
        send(.command(.collapse))
        try await expectNothingLeft()
    }

    @Test func itLeavesByItselfWhenNobodyDoesAnything() async throws {
        welcome.timeLimit = { _ in 0.05 }
        welcome.show()
        try await until { welcome.step == nil }
        try await expectNothingLeft()
    }

    @Test func itsTimeStandsStillWhileTheIslandIsOpenOrHidden() async throws {
        welcome.timeLimit = { _ in 0.05 }
        send(.suppress(.fullscreen, true))
        welcome.show()
        try await Task.sleep(for: .milliseconds(300))
        #expect(welcome.step == .open)
        #expect(!welcome.isWaiting)
        send(.suppress(.fullscreen, false))
        #expect(peeking == WelcomeStep.activityID)
        send(.command(.expand))
        try await Task.sleep(for: .milliseconds(300))
        #expect(welcome.step == .open)
        send(.command(.collapse))
        try await until { welcome.step == nil }
        try await expectNothingLeft()
    }

    @Test func theNoteToMoveLiltStaysUntilOKAndComesOnce() async throws {
        saveWhatIsSaid(in: MemoryDefaults())
        welcome.showMoveNote()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title == "Move Lilt to Applications")
        // Reading it on the open page is not an answer.
        send(.pointerEntered, .pointerRested, .command(.collapse), .pointerExited)
        #expect(title == "Move Lilt to Applications")
        pressSkip()
        try await expectNothingLeft()
        welcome.showMoveNote()
        try await expectNothingLeft()
    }

    @Test func theNoteToMoveLiltLeavesByItself() async throws {
        saveWhatIsSaid(in: MemoryDefaults())
        welcome.timeLimit = { _ in 0.05 }
        welcome.showMoveNote()
        #expect(peeking == WelcomeStep.activityID)
        try await until { welcome.step == nil }
        try await expectNothingLeft()
        welcome.showMoveNote()
        try await expectNothingLeft()
    }

    /// Lilt is not all set in a folder it has to leave.
    @Test func theWelcomeEndsWithTheNoteInAFolderToLeave() {
        defer { welcome.stop() }
        welcome.asksToMove = { true }
        welcome.show()
        #expect(title?.hasPrefix("Rest the pointer here") == true)
        dropFile()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title == "Move Lilt to Applications")
    }

    /// "Welcome to Lilt" in the menu takes the place of a note nobody has answered.
    @Test func theNoteComesBackAfterAWelcomeThatReplacedIt() {
        defer { welcome.stop() }
        saveWhatIsSaid(in: MemoryDefaults())
        welcome.showMoveNote()
        #expect(title == "Move Lilt to Applications")
        welcome.show()
        #expect(title?.hasPrefix("Rest the pointer here") == true)
        dropFile()
        #expect(peeking == WelcomeStep.activityID)
        #expect(title == "Move Lilt to Applications")
    }

    @Test func theNoteComesBackAtTheNextLaunchIfLiltQuitsBeforeAnAnswer() {
        let defaults = MemoryDefaults()
        for _ in 1...2 {
            saveWhatIsSaid(in: defaults)
            welcome.showMoveNote()
            #expect(title == "Move Lilt to Applications")
            welcome.stop()
            #expect(title == nil)
        }
    }

    /// Whoever skips wants no pop-up now. The note has not been said, so a later launch says it.
    @Test func skippingTheWelcomeLeavesTheNoteForALaterLaunch() async throws {
        var asked = false
        welcome.asksToMove = {
            asked = true
            return true
        }
        welcome.show()
        pressSkip()
        #expect(!asked)
        try await expectNothingLeft()
    }

    @Test func itCanBeShownAgainFromTheStart() async throws {
        welcome.show()
        send(.pointerEntered, .pointerRested, .command(.collapse), .pointerExited)
        #expect(welcome.step == .dropFile)
        welcome.show()
        #expect(welcome.step == .open)
        #expect(peeking == WelcomeStep.activityID)
        pressSkip()
        welcome.show()
        #expect(peeking == WelcomeStep.activityID)
        welcome.stop()
        try await expectNothingLeft()
    }

    @Test func theWordsFollowTheSettingWhileItIsShown() {
        defer { welcome.stop() }
        var opensOnHover = true
        welcome.opensOnHover = { opensOnHover }
        welcome.show()
        opensOnHover = false
        welcome.settingsChanged()
        #expect(title?.hasPrefix("Click here") == true)
        send(.clicked)
        #expect(welcome.step == .dropFile)
    }

    @Test func theKeysFollowTheSettingWhileTheyAreShown() {
        defer { welcome.stop() }
        var shortcut: String? = "⌃⌥L"
        welcome.shortcut = { shortcut }
        welcome.show()
        send(.clicked, .command(.collapse))
        dropFile()
        #expect(title == "Press ⌃⌥L")
        shortcut = "⌥Space"
        welcome.settingsChanged()
        #expect(title == "Press ⌥Space")
        shortcut = nil
        welcome.settingsChanged()
        #expect(welcome.step == .farewell)
    }

    @Test func itsTimeStandsStillBehindAnotherPopUpThatWaits() async throws {
        welcome.timeLimit = { _ in 0.05 }
        let question = GenericContent(title: "Deploy?", symbol: "questionmark", actions: [ActivityAction(id: "0", title: "Yes", symbol: nil)])
        host.upsert(Activity(id: "question", source: "test", priority: .active, content: .generic(question),
                             startedAt: Date(), holdsPeek: true), alert: true)
        welcome.show()
        #expect(peeking == "question")
        try await Task.sleep(for: .milliseconds(300))
        #expect(welcome.step == .open)
        #expect(!welcome.isWaiting)
        host.end("question")
        #expect(peeking == WelcomeStep.activityID)
        try await until { welcome.step == nil }
        try await expectNothingLeft()
    }

    /// Otherwise opening the island now and then would keep the welcome in the wings for ever.
    @Test func itsTimeGoesOnWhereItStopped() async throws {
        var now: TimeInterval = 100
        host.uptime = { now }
        welcome.timeLimit = { _ in 60 }
        welcome.show()
        now += 30
        send(.command(.expand))
        now += 500
        send(.command(.collapse))
        #expect(welcome.step == .open)
        now += 29.95
        send(.command(.expand), .command(.collapse))
        try await until { welcome.step == nil }
        try await expectNothingLeft()
    }

    /// The model's rules: the first peek that waits stays, and the next one has its turn after it.
    @Test func aQuestionWaitsBesideItAndAsksNext() throws {
        let questions = QuestionSource()
        var now: TimeInterval = 100
        var replies: [CommandReply.Outcome] = []
        host.uptime = { now }
        questions.reply = { outcome, _ in replies.append(outcome) }
        questions.start(host)
        defer { questions.stop() }
        welcome.show()
        let payload = try QuestionRequest(title: "Deploy?", buttons: ["Yes", "No"], process: getppid()).encoded()
        let id = QuestionRequest.activityID(for: "a")
        guard case .asking = questions.handle(payload, request: "a") else { Issue.record("not asked"); return }
        #expect(peeking == WelcomeStep.activityID)
        #expect(presentation.bubble?.id == id)

        now += 10
        pressSkip()
        #expect(peeking == id)
        // The second half of a double click on Skip lands on the question's first button.
        now += 0.2
        questions.perform("0", on: id)
        #expect(replies.isEmpty)
        now += 0.5
        questions.perform("0", on: id)
        #expect(replies == [.pressed(0)])
    }

    @Test func aTimerAndTheVolumeKeepWorkingDuringIt() throws {
        let timers = TimerSource(defaults: MemoryDefaults())
        timers.start(host)
        defer {
            timers.stop()
            welcome.stop()
        }
        welcome.show()
        let timer = try #require(timers.startTimer(duration: 60, label: "Tea"))
        // Its own peek would be over in a moment, so the one that waits stays.
        #expect(peeking == WelcomeStep.activityID)
        #expect(presentation.bubble?.id == timer)
        host.hud(HUDState(kind: .volume, level: 0.5))
        #expect(presentation.kind == .hud)
        send(.swipe(.up))
        #expect(peeking == WelcomeStep.activityID)
        // Put away by the user, it leaves the wings to the newer activity.
        send(.dismissPeek)
        guard case .compact(let primary, let secondary) = presentation else { Issue.record("\(presentation)"); return }
        #expect(primary.id == timer)
        #expect(secondary?.id == WelcomeStep.activityID)
    }

    /// A press on Skip reaches the button, and one on the words opens the island.
    @Test func skipTakesPressesAndTheWordsOpenTheIsland() throws {
        _ = NSApplication.shared
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        defer {
            welcome.stop()
            window.panel.contentView = nil
            window.panel.close()
        }
        welcome.show()
        window.host.layoutSubtreeIfNeeded()
        let activity = try #require(controller.model.activities[WelcomeStep.activityID])
        let frames = controller.layout.peekActionFrames(for: activity)
        try #require(frames.count == 1)
        func taker(x: Double, y: Double) -> NSView? {
            window.host.hitTest(NSPoint(x: window.host.bounds.midX + x, y: window.host.bounds.maxY - y))
        }
        let skip = taker(x: frames[0].x + frames[0].width / 2, y: frames[0].y + frames[0].height / 2)
        #expect(skip != nil && skip !== window.host)
        #expect(taker(x: frames[0].x - 12, y: frames[0].y + frames[0].height / 2) === window.host)
        #expect(taker(x: 0, y: 50) === window.host)
    }

    @Test func voiceOverReadsEachStepAndEverySymbolExists() throws {
        for step in [WelcomeStep.open, .dropFile, .pressShortcut("⌃⌥L"), .farewell, .moveToApplications] {
            for opensOnHover in [true, false] {
                let activity = step.activity(opensOnHover: opensOnHover, now: Date())
                guard case .generic(let content) = activity.content else { Issue.record("not generic"); return }
                #expect(PeekDetail.spoken(PeekDetail.lines(for: activity)) == "\(content.title), \(try #require(content.subtitle))")
                #expect(NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil) != nil, "\(content.symbol)")
            }
        }
    }
}

@Suite("First launch")
@MainActor
struct FirstLaunchTests {
    @Test func theWelcomeIsForTheFirstLaunchOnlyEvenIfLiltQuitsInTheMiddle() {
        let defaults = MemoryDefaults()
        let first = Preferences(defaults: defaults)
        #expect(first.isFirstLaunch)
        first.welcomeStarted()
        // Nothing else is stored, as when Lilt crashes a moment later.
        #expect(!Preferences(defaults: defaults).isFirstLaunch)
    }

    /// Any value that Lilt 1.0.0 stored: a file on the shelf, or a setting in either position.
    @Test(arguments: [("shelfPaths", ["/tmp/a.txt"]), ("shelfPaths", [String]()), ("haptics", false), ("expandOnHover", true),
                      ("shortcut", "none")] as [(String, any Sendable)])
    func whoUsedAnEarlierLiltDoesNotGetIt(key: String, value: any Sendable) {
        let defaults = MemoryDefaults()
        defaults.set(value, forKey: key)
        #expect(!Preferences(defaults: defaults).isFirstLaunch)
    }

    @Test func aPlaceToLeaveIsKeptEvenAfterAnotherOne() {
        let defaults = MemoryDefaults()
        #expect(!Preferences(defaults: defaults).saidToLeave("/Users/ada/Downloads"))
        Preferences(defaults: defaults).storeSaidToLeave("/Users/ada/Downloads")
        #expect(!Preferences(defaults: defaults).saidToLeave("/Users/ada/Desktop"))
        Preferences(defaults: defaults).storeSaidToLeave("/Users/ada/Desktop")
        #expect(Preferences(defaults: defaults).saidToLeave("/Users/ada/Downloads"))
        #expect(Preferences(defaults: defaults).saidToLeave("/Users/ada/Desktop"))
    }

    @Test func readingThePreferencesStoresNothing() {
        let defaults = MemoryDefaults()
        _ = Preferences(defaults: defaults)
        #expect(Preferences(defaults: defaults).isFirstLaunch)
    }
}
