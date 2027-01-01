import AppKit
import LiltCore
import Testing
@testable import Lilt

/// What Return does, with the real timers, Stay Awake, notes and shell behind it, and a pasteboard and folder of its own.
@MainActor
@Suite("Quick line acts")
struct QuickLineSourceTests {
    @MainActor
    private final class Desk {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltLine-\(UUID().uuidString)", isDirectory: true)
        let pasteboard = NSPasteboard.withUniqueName()
        let controller = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let host: ActivityHost
        let timers = TimerSource(defaults: MemoryDefaults())
        let keepAwake = KeepAwakeSource(acquireAssertion: { _ in 1 }, releaseAssertion: { _ in })
        let clipboard: ClipboardSource
        let line = QuickLine()
        let source: QuickLineSource
        private(set) var opened: [String] = []
        var file: URL { folder.appendingPathComponent("quick-line.json") }

        init(book: String? = nil, isFolder: Bool = false, prepare: (URL) -> Void = { _ in }) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("quick-line.json")
            if let book { try? Data(book.utf8).write(to: file) }
            if isFolder { try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
            prepare(file)
            controller.watchClicks = { _ in nil }
            host = ActivityHost(controller: controller)
            clipboard = ClipboardSource(pasteboard: pasteboard, storageDirectory: folder, imageDirectory: folder, frontApp: { nil })
            timers.playsSound = false
            timers.start(host)
            keepAwake.start(host)
            clipboard.start(host)
            var open: (String) -> Void = { _ in }
            source = QuickLineSource(line: line, host: host, reach: .init(
                timers: timers, keepAwake: keepAwake, clipboard: clipboard, send: { [controller] in controller.send($0) },
                model: { [controller] in controller.model }, media: { _ in }, openSettings: { open("settings") }),
                file: file, apps: LineApps(folders: []), openFile: { open($0.path) })
            open = { [weak self] in self?.opened.append($0) }
            controller.send(.openLine)
        }

        func close() {
            source.shutdown()
            timers.stop()
            keepAwake.stop()
            clipboard.stop()
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }

        /// Types it and presses Return.
        func enter(_ text: String) {
            if controller.model.expansion.page != .line { controller.send(.openLine) }
            line.clear()
            for key in text { line.type(line.text + String(key)) }
            line.accept()
        }

        var copied: String? { pasteboard.string(forType: .string) }
        var receipt: GenericContent? {
            if case .generic(let content)? = host.activity("line")?.content { content } else { nil }
        }

        func undoFromTheReceipt() { source.perform("undo", on: "line") }
    }

    private func words(of activity: Activity?) -> GenericContent? {
        if case .generic(let content)? = activity?.content { content } else { nil }
    }

    @Test func anAnswerIsCopiedAndTheIslandClosesAndSaysSo() {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("18% of 240")
        #expect(desk.copied == "43.2")
        #expect(!desk.controller.model.isExpanded)
        #expect(desk.controller.model.peek == "line")
        #expect(desk.receipt?.title == "43.2" && desk.receipt?.subtitle == "Copied")
        #expect(desk.receipt?.actions == [])
        #expect(desk.line.tape.first?.line == "18% of 240")
    }

    @Test func aPinnedIslandStaysOpenForTheNextLine() {
        let desk = Desk()
        defer { desk.close() }
        desk.controller.send(.setPinned(true))
        desk.enter("6*7")
        #expect(desk.copied == "42")
        #expect(desk.controller.model.expansion.page == .line)
        #expect(desk.controller.model.isEditing)
    }

    @Test func aTimerStartsAndUndoStopsIt() throws {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("15m tea")
        let id = try #require(desk.controller.model.activities.ranked.first { $0.source == "timer" }?.id)
        #expect(desk.controller.model.peek == id)
        desk.controller.send(.openLine)
        #expect(desk.line.undoName == "the Tea timer")
        desk.enter("undo")
        guard case .timer(let timer)? = desk.host.activity(id)?.content else { return #expect(Bool(false), "the timer is gone at once") }
        #expect(timer.isStopped)
        #expect(desk.line.undoName == nil)
    }

    @Test func theNinthTimerIsRefusedAndTheLineStays() {
        let desk = Desk()
        defer { desk.close() }
        for number in 1...8 { desk.enter("timer 20 t\(number)") }
        desk.enter("15m tea")
        #expect(desk.line.text == "15m tea")
        #expect(desk.line.chosen?.answer == "8 timers are the most")
        #expect(desk.controller.model.isExpanded)
    }

    /// What a part that is off would do is not done, and nothing says it was.
    @Test(arguments: [("15m tea", "Timers is off in Settings"), ("focus 20", "Timers is off in Settings"), ("awake 1h", "Stay Awake is off in Settings")])
    func aPartThatIsOffDoesNothingAndTheLineStays(_ text: String, _ refusal: String) {
        let desk = Desk()
        defer { desk.close() }
        var behavior = desk.controller.model.behavior
        behavior.toolbox = Toolbox(off: [.timers, .stayAwake])
        desk.controller.send(.setBehavior(behavior))
        desk.enter(text)
        #expect(desk.line.text == text)
        #expect(desk.line.chosen?.answer == refusal)
        #expect(desk.controller.model.isExpanded && desk.line.undoName == nil && !desk.keepAwake.isActive)
    }

    /// The Mac is not kept awake by a part the user turned off since.
    @Test func undoDoesNotBringBackAPartThatIsOff() {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("awake 1h")
        desk.enter("awake off")
        #expect(!desk.keepAwake.isActive && desk.line.undoName != nil)
        var behavior = desk.controller.model.behavior
        behavior.toolbox = Toolbox(off: [.stayAwake])
        desk.controller.send(.setBehavior(behavior))
        desk.undoFromTheReceipt()
        #expect(!desk.keepAwake.isActive)
    }

    @Test func undoLeavesTheNoteAloneWhileTheClipboardIsOff() {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("note buy milk")
        #expect(desk.clipboard.content.scratchpad == "buy milk")
        var behavior = desk.controller.model.behavior
        behavior.toolbox = Toolbox(off: [.clipboard])
        desk.controller.send(.setBehavior(behavior))
        desk.undoFromTheReceipt()
        #expect(desk.clipboard.content.scratchpad == "buy milk")
    }

    @Test func aCommandThatEndsIsNotOnOfferToBeStopped() async {
        let desk = desk("wait", "sleep 0.5")
        defer { desk.close() }
        desk.enter("wait")
        desk.controller.send(.openLine)
        for key in "stop wait" { desk.line.type(desk.line.text + String(key)) }
        #expect(desk.line.chosen?.act == .stopRun("line.run.1"))
        #expect(await until { desk.line.runs.isEmpty })
        #expect(desk.line.chosen?.act != .stopRun("line.run.1"))
    }

    @Test func aTimerThatWasPausedElsewhereIsNotResumedByPausingIt() throws {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("15m tea")
        let id = try #require(desk.controller.model.activities.ranked.first { $0.source == "timer" }?.id)
        desk.controller.send(.openLine)
        for key in "pause tea" { desk.line.type(desk.line.text + String(key)) }
        #expect(desk.line.chosen?.answer == "Pause Tea")
        desk.timers.toggle(id)
        desk.line.accept()
        guard case .timer(let timer)? = desk.host.activity(id)?.content else { return #expect(Bool(false), "the timer is gone") }
        #expect({ if case .paused = timer.phase { true } else { false } }())
        #expect(desk.line.chosen?.answer != "Pause Tea")
    }

    @Test func twoCommandsWithOneNameRunTheOneThatWasChosen() async {
        let desk = desk("greet", "echo first")
        defer { desk.close() }
        desk.source.change { $0.commands.append(LineCommand(name: "greet", script: "echo second")) }
        desk.controller.send(.openLine)
        for key in "greet" { desk.line.type(desk.line.text + String(key)) }
        let second = desk.line.readings.firstIndex { $0.reading == "echo second" }
        #expect(second != nil)
        desk.line.accept(second ?? 0)
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Done") == true })
        desk.source.perform("copy", on: "line.run.1")
        #expect(desk.copied == "second")
    }

    @Test func aRunningTimerIsPausedLengthenedAndStoppedByName() throws {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("15m tea")
        let id = try #require(desk.controller.model.activities.ranked.first { $0.source == "timer" }?.id)
        func timer() -> TimerContent? { if case .timer(let timer)? = desk.host.activity(id)?.content { timer } else { nil } }
        desk.enter("add 5 min to tea")
        #expect(timer()?.duration == 1200)
        desk.enter("pause tea")
        #expect({ if case .paused? = timer()?.phase { true } else { false } }())
        desk.enter("undo")
        #expect({ if case .running? = timer()?.phase { true } else { false } }())
        desk.enter("stop tea")
        #expect(timer()?.isStopped == true)
        desk.enter("undo")
        #expect({ if case .running? = timer()?.phase { true } else { false } }())
    }

    @Test func stayAwakeComesOnAndGoesOffAgain() {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("awake 2h")
        #expect(desk.keepAwake.isActive)
        desk.enter("undo")
        #expect(!desk.keepAwake.isActive)
        desk.enter("awake")
        #expect(desk.keepAwake.isActive && desk.keepAwake.state.endsAt == nil)
        desk.enter("awake off")
        #expect(!desk.keepAwake.isActive)
        #expect(desk.receipt?.actions.map(\.title) == ["Undo"])
        desk.undoFromTheReceipt()
        #expect(desk.keepAwake.isActive && desk.keepAwake.state.endsAt == nil)
    }

    @Test func aNoteIsAddedToTheNoteAndTakenBack() {
        let desk = Desk()
        defer { desk.close() }
        desk.clipboard.updateScratchpad("first")
        desk.enter("note buy milk")
        #expect(desk.clipboard.content.scratchpad == "first\nbuy milk")
        desk.undoFromTheReceipt()
        #expect(desk.clipboard.content.scratchpad == "first")
        // What was written since stays, and the note with it.
        desk.enter("note call Sam")
        desk.clipboard.updateScratchpad("first\ncall Sam\nand more")
        desk.undoFromTheReceipt()
        #expect(desk.clipboard.content.scratchpad == "first\ncall Sam\nand more")
        #expect(desk.receipt?.title == "Too late to undo")
    }

    @Test func aFullNoteTakesNothingAndTheLineStays() {
        let desk = Desk()
        defer { desk.close() }
        let full = String(repeating: "a", count: ClipboardContent.maximumNoteLength)
        desk.clipboard.updateScratchpad(full)
        desk.enter("note one more")
        #expect(desk.clipboard.content.scratchpad == full)
        #expect(desk.line.chosen?.answer == "Your note is full")
    }

    @Test func aSnippetIsSavedForTheNextLaunchAndCopied() throws {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("snippet sig: Best, Ada")
        #expect(desk.receipt?.subtitle == "Snippet saved")
        desk.enter("sig")
        #expect(desk.copied == "Best, Ada")
        let saved = try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: desk.file))
        #expect(saved.snippets == [LineSnippet(name: "sig", text: "Best, Ada")])
        let mode = try FileManager.default.attributesOfItem(atPath: desk.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        desk.enter("snippet sig: Cheers")
        desk.undoFromTheReceipt()
        #expect(desk.source.book.snippets == [LineSnippet(name: "sig", text: "Best, Ada")])
        // One that was changed since stays as it is.
        desk.enter("snippet sig: Cheers")
        desk.source.change { $0.keep(LineSnippet(name: "sig", text: "Yours")) }
        desk.undoFromTheReceipt()
        #expect(desk.source.book.snippets == [LineSnippet(name: "sig", text: "Yours")])
    }

    @Test func theSameSnippetRetriesAFailedWrite() throws {
        let desk = Desk()
        defer { desk.close() }
        try FileManager.default.createDirectory(at: desk.file, withIntermediateDirectories: false)
        for _ in 0..<2 {
            desk.enter("snippet sig: Hello")
            #expect(desk.line.chosen?.answer == "Could not save it")
            #expect(desk.line.bookError != nil)
            #expect(desk.receipt == nil)
        }
        try FileManager.default.removeItem(at: desk.file)
        desk.enter("snippet sig: Hello")
        #expect(desk.line.bookError == nil)
        #expect(desk.receipt != nil)
        #expect(try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: desk.file)).snippets == [LineSnippet(name: "sig", text: "Hello")])
    }

    @Test func aSnippetIsNeitherShownOnTheClosedIslandNorKeptInTheHistory() {
        let desk = Desk()
        defer { desk.close() }
        desk.source.change { $0.keep(LineSnippet(name: "wifi", text: "correct horse battery")) }
        desk.enter("wifi")
        #expect(desk.copied == "correct horse battery")
        #expect(desk.receipt?.title == "wifi" && desk.receipt?.subtitle == "Copied")
        desk.clipboard.refreshNow()
        #expect(desk.clipboard.content.items.isEmpty)
        // What another app copies still is.
        desk.pasteboard.clearContents()
        desk.pasteboard.setString("from elsewhere", forType: .string)
        desk.clipboard.refreshNow()
        #expect(desk.clipboard.content.items.map(\.text) == ["from elsewhere"])
    }

    @Test func anUndoKnowsWhatWasTouchedSince() throws {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("15m tea")
        let id = try #require(desk.controller.model.activities.ranked.first { $0.source == "timer" }?.id)
        desk.enter("pause tea")
        desk.timers.toggle(id)
        desk.enter("undo")
        guard case .timer(let timer)? = desk.host.activity(id)?.content, case .running = timer.phase else { return #expect(Bool(false), "it is paused again") }
        desk.enter("awake 2h")
        desk.keepAwake.startAwake(duration: 60)
        desk.enter("undo")
        #expect(desk.keepAwake.isActive)
    }

    @Test func aBookFromElsewhereIsClosedToOthersAndAFolderInItsPlaceDoesNoHarm() throws {
        let desk = Desk(book: #"{"snippets":[{"name":"sig","text":"Best"}]}"#)
        defer { desk.close() }
        #expect(desk.source.book.snippets.count == 1)
        #expect(try FileManager.default.attributesOfItem(atPath: desk.file.path)[.posixPermissions] as? Int == 0o600)
        let other = Desk(isFolder: true)
        defer { other.close() }
        #expect(other.source.book == LineBook())
        other.enter("6*7")
        #expect(try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: other.file)).tape.count == 1)
    }

    @Test func aBookThatCannotBeReadIsPutAsideAndNotLost() throws {
        let desk = Desk(book: "not a book")
        defer { desk.close() }
        #expect(desk.source.book == LineBook())
        desk.enter("6*7")
        #expect(try String(contentsOf: desk.folder.appendingPathComponent("quick-line.unreadable.json"), encoding: .utf8) == "not a book")
        #expect(try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: desk.file)).tape.count == 1)
    }

    @Test func aSecondUnreadableBookKeepsBothCopies() throws {
        let desk = Desk(book: "second")
        defer { desk.close() }
        let first = desk.folder.appendingPathComponent("quick-line.unreadable.json")
        try Data("first".utf8).write(to: first)
        desk.enter("6*7")
        #expect(try String(contentsOf: first, encoding: .utf8) == "first")
        #expect(try String(contentsOf: desk.folder.appendingPathComponent("quick-line.unreadable 2.json"), encoding: .utf8) == "second")
        #expect(try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: desk.file)).tape.count == 1)
    }

    @Test func aBookBehindALinkIsReadAndStaysAsOpenAsItIs() throws {
        let desk = Desk { file in
            let target = file.deletingLastPathComponent().appendingPathComponent("target")
            let data = Data(#"{"snippets":[{"name":"sig","text":"Hello"}]}"#.utf8)
            try? data.write(to: target)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            try? FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        }
        defer { desk.close() }
        let target = desk.folder.appendingPathComponent("target")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: desk.file.path) == target.path)
        #expect(desk.source.book.snippets.map(\.name) == ["sig"])
        #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o700)
    }

    /// It would be put aside at the next launch, and every snippet would seem lost.
    @Test func aBookThatWouldBeTooLargeToReadIsNotSaved() throws {
        let desk = Desk()
        defer { desk.close() }
        let isSaved = desk.source.change { $0.snippets.append(LineSnippet(name: "sig", text: "Best, Ada")) }
        #expect(isSaved)
        let long = String(repeating: "a", count: QuickLineSource.maximumBookSize)
        let isLongSaved = desk.source.change { $0.snippets.append(LineSnippet(name: "log", text: long)) }
        #expect(!isLongSaved)
        #expect(desk.source.book.snippets.map(\.name) == ["sig"])
        #expect(try JSONDecoder().decode(LineBook.self, from: Data(contentsOf: desk.file)).snippets.map(\.name) == ["sig"])
    }

    @Test func aFileThatIsGoneIsNotOpened() throws {
        let desk = Desk()
        defer { desk.close() }
        let file = desk.folder.appendingPathComponent("plan.txt")
        try Data("x".utf8).write(to: file)
        let reading = LineReading(.file, "plan.txt", act: .open(path: file.path))
        #expect(desk.line.perform(reading, reading.act) == nil)
        #expect(desk.opened == [file.path])
        try FileManager.default.removeItem(at: file)
        #expect(desk.line.perform(reading, reading.act) == "It is not there any more")
        #expect(desk.opened.count == 1)
    }

    @Test func settingsAndPagesOpen() {
        let desk = Desk()
        defer { desk.close() }
        desk.enter("clipboard")
        #expect(desk.controller.model.expansion.page == .activity(IslandModel.clipboardID))
        desk.enter("settings")
        #expect(desk.opened == ["settings"])
        #expect(!desk.controller.model.isExpanded)
    }

    // MARK: Commands

    private func desk(_ name: String, _ script: String, showsOutput: Bool = false) -> Desk {
        let desk = Desk()
        desk.source.change { $0.commands = [LineCommand(name: name, script: script, showsOutput: showsOutput)] }
        return desk
    }

    @Test func aCommandRunsAndItsLastLineIsShownWhereThatIsWanted() async {
        let desk = desk("greet", "echo working; echo hello", showsOutput: true)
        defer { desk.close() }
        desk.enter("greet")
        #expect(!desk.controller.model.isExpanded)
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle == "hello" })
        let result = words(of: desk.host.activity("line.run.1"))
        #expect(result?.actions.map(\.title) == ["Copy Output"])
        desk.source.perform("copy", on: "line.run.1")
        #expect(desk.copied == "working\nhello")
    }

    @Test func typedWordsAreArgumentsAndNeverPartOfTheScript() async {
        let desk = desk("say", "printf '[%s]'", showsOutput: true)
        defer { desk.close() }
        desk.enter("say $(whoami) a;b it's \"x")
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle == "[$(whoami)][a;b][it's][\"x]" })
    }

    @Test func aCommandThatFailsSaysSoAndKeepsItsOutput() async {
        let desk = desk("break", "echo no such thing >&2; exit 3")
        defer { desk.close() }
        desk.enter("break")
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle?.contains("status 3") == true })
        desk.source.perform("copy", on: "line.run.1")
        #expect(desk.copied == "no such thing")
    }

    @Test func aRunningCommandCanBeStopped() async {
        let desk = desk("wait", "sleep 60")
        defer { desk.close() }
        desk.enter("wait")
        #expect(words(of: desk.host.activity("line.run.1"))?.actions.map(\.title) == ["Stop"])
        desk.source.perform("stop", on: "line.run.1")
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Stopped") == true })
        #expect(desk.line.runs.isEmpty)
    }

    @Test func aCommandThatWasPutAsideCanStillBeStopped() async {
        let desk = desk("serve", "sleep 60")
        defer { desk.close() }
        desk.enter("serve")
        desk.source.dismiss("line.run.1")
        #expect(desk.host.activity("line.run.1") == nil)
        #expect(desk.line.runs.map(\.name) == ["serve"])
        desk.enter("stop serve")
        #expect(words(of: desk.host.activity("line.run.1"))?.subtitle == "Stopping")
        #expect(await until { desk.line.runs.isEmpty })
        #expect(words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Stopped") == true)
    }

    @Test func aCommandThatIgnoresStopOffersForceStopAfterTheGracePeriod() async throws {
        let desk = Desk()
        defer { desk.close() }
        let ready = desk.folder.appendingPathComponent("ready")
        let script = "trap '' TERM; touch '\(ready.path)'; sleep 60"
        desk.source.change { $0.commands = [LineCommand(name: "serve", script: script)] }
        desk.enter("serve")
        try #require(await until { FileManager.default.fileExists(atPath: ready.path) })
        desk.source.dismiss("line.run.1")
        desk.enter("stop serve")
        desk.enter("stop serve")
        #expect(desk.line.chosen?.answer == "Stopping serve")
        #expect(words(of: desk.host.activity("line.run.1"))?.actions.isEmpty == true)
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.actions.first?.title == "Force Stop" })
        #expect(desk.line.chosen?.answer == "Force Stop serve")
        desk.line.accept()
        #expect(await until { desk.line.runs.isEmpty })
        #expect(words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Stopped") == true)
    }

    @Test func quittingStopsWhatRunsAndNotWhatACommandLeftRunningOnPurpose() async throws {
        let desk = Desk()
        defer { desk.close() }
        func script(_ name: String, _ rest: String) -> LineCommand {
            LineCommand(name: name, script: "trap '' TERM; sleep 60 & echo $! > '\(desk.folder.appendingPathComponent(name).path)'\(rest)")
        }
        func pid(_ name: String) -> pid_t? {
            (try? String(contentsOf: desk.folder.appendingPathComponent(name), encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        desk.source.change { $0.commands = [script("left", ""), script("serve", "; sleep 60")] }
        desk.enter("left")
        try #require(await until { desk.line.runs.isEmpty && pid("left") != nil })
        desk.enter("serve")
        // Without its place on the island it still runs.
        desk.source.dismiss("line.run.2")
        try #require(await until { pid("serve") != nil })
        let left = try #require(pid("left")), serve = try #require(pid("serve"))
        defer { kill(left, SIGKILL) }
        desk.source.shutdown()
        #expect(await until { desk.line.runs.isEmpty && kill(serve, 0) != 0 })
        #expect(kill(left, 0) == 0)
    }

    @Test func aCommandThatWritesWithoutEndIsStopped() async {
        let ended = Ended()
        let run = LineRun(LineCommand(name: "flood", script: "while :; do echo lilt; done"), words: [], mostWritten: 200_000) { _, _, _ in ended.isTrue = true }
        defer { run?.signal(SIGKILL) }
        #expect(run != nil)
        #expect(await until { ended.isTrue })
        #expect(run?.wroteTooMuch == true && run?.isRunning == false)
        #expect((run?.output?.count ?? 0) <= 200_000)
    }

    @MainActor private final class Ended { var isTrue = false }

    @Test func aCommandThatDoesNotListenIsKeptSmallAndEndsTheSecondTime() async throws {
        let ended = Ended()
        let run = try #require(LineRun(LineCommand(name: "flood", script: "trap '' TERM; while :; do echo lilt; done"), words: [], mostWritten: 200_000) { _, _, _ in ended.isTrue = true })
        defer { run.signal(SIGKILL) }
        #expect(await until { run.wroteTooMuch })
        let output = try #require(run.output)
        #expect(output.utf8.count <= 200_000)
        #expect(run.isRunning && !ended.isTrue)
        #expect(await until {
            run.stop()
            return ended.isTrue
        })
    }

    /// A program in the background can keep writing after the command ends.
    @Test func whatACommandLeavesBehindDoesNotFillTheDisk() async throws {
        let ended = Ended()
        let script = "(for i in $(seq 300); do printf '%010000d' 0; sleep 0.002; done) & echo started"
        let run = try #require(LineRun(LineCommand(name: "serve", script: script), words: [], mostWritten: 200_000) { _, _, _ in ended.isTrue = true })
        defer { run.signal(SIGKILL) }
        #expect(await until { ended.isTrue })
        #expect(run.output?.hasPrefix("started") == true || run.output?.hasSuffix("started") == true)
        #expect(run.hasLeft && !run.wroteTooMuch)
        let output = run.output
        #expect(await until(looks: 1500) { !run.hasLeft })
        #expect(run.output == output)
    }

    @Test func whatACommandWroteIsCopiedAndNotShown() async {
        let desk = desk("token", "echo k3y-16C7e42F292c6912E7710c838347")
        defer { desk.close() }
        desk.enter("token")
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Done") == true })
        desk.source.perform("copy", on: "line.run.1")
        #expect(desk.copied == "k3y-16C7e42F292c6912E7710c838347")
    }

    @Test func aCommandThatWasEditedMeanwhileIsShownBeforeItRuns() async {
        let desk = desk("greet", "echo old")
        defer { desk.close() }
        desk.controller.send(.openLine)
        for key in "greet" { desk.line.type(desk.line.text + String(key)) }
        desk.source.change { $0.commands[0].script = "echo new" }
        desk.line.accept()
        #expect(desk.host.activity("line.run.1") == nil)
        #expect(desk.line.chosen?.reading == "echo new")
        desk.line.accept()
        #expect(await until { self.words(of: desk.host.activity("line.run.1"))?.subtitle?.hasPrefix("Done") == true })
        desk.source.perform("copy", on: "line.run.1")
        #expect(desk.copied == "new")
    }

    @Test func aCommandOfPastedTextDoesNotRunHoweverItIsAskedFor() {
        let desk = desk("greet", "echo hello")
        defer { desk.close() }
        desk.line.type("greet")
        desk.line.accept()
        let reading = LineReading(.command, "Run greet", act: .run(LineCommand(name: "greet", script: "echo hello"), words: []))
        #expect(desk.line.perform(reading, reading.act) == "Not from pasted text")
        #expect(desk.host.activity("line.run.1") == nil)
    }
}

extension PointerTests {
    /// The line on the open island, typed on with keys.
    @MainActor
    @Suite("Quick line's page")
    struct QuickLinePageTests {
        private func open(_ island: PointedIsland) async throws {
            island.controller.send(.openLine)
            await island.until { island.pointer.panel.firstResponder is NSText }
            try #require(island.pointer.panel.firstResponder is NSText, "the line did not take the keys")
        }

        @Test func aPressOnHomesLineOpensItReadyToType() async throws {
            let island = PointedIsland()
            defer { island.close() }
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.4)
            let opener = try #require(await island.pointer.spoken().first { $0.words == "Quick line" && $0.role == .button })
            let area = island.pointer.area(of: opener)
            await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            await island.until { island.pointer.panel.firstResponder is NSText }
            #expect(island.controller.model.expansion.page == .line)
            #expect(island.controller.model.isEditing)
            await island.pointer.type("6*7")
            #expect(island.actions.line.text == "6*7")
            #expect(island.actions.line.chosen?.answer == "42")
        }

        /// The timer that was being typed on Home gives the keys to the line.
        @Test func aPressOnHomesLineTakesTheKeysFromItsTimer() async throws {
            let island = PointedIsland()
            defer { island.close() }
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.4)
            func press(_ name: String) async throws {
                let button = try #require(await island.pointer.spoken().first { $0.words == name && $0.role == .button })
                let area = island.pointer.area(of: button)
                await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            }
            try await press("Another timer")
            await island.until { island.pointer.panel.firstResponder is NSText }
            await island.pointer.type("4")
            try await press("Quick line")
            await island.pointer.settle(0.4)
            #expect(island.controller.model.expansion.page == .line)
            #expect(island.controller.model.isEditing)
            await island.pointer.type("6*7")
            #expect(island.actions.line.text == "6*7")
        }

        /// The keys that answer an agent on other pages are digits here.
        @Test func digitsAndBracketsAreTyped() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            for (key, code) in [("1", 18), ("2", 19), ("[", 33), ("]", 30)] as [(String, UInt16)] { island.pointer.press(key, code: code) }
            await island.pointer.settle()
            #expect(island.actions.line.text == "12[]")
            #expect(island.controller.model.expansion.page == .line)
        }

        @Test func returnTakesTheAnswerFromTheKeyboard() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var done: [LineAct] = []
            island.actions.line.perform = { _, act in done.append(act); return nil }
            try await open(island)
            await island.pointer.type("6*7")
            island.pointer.press("\r", code: 36)
            await island.pointer.settle()
            #expect(done == [.copy("42", shown: "42")])
            #expect((island.pointer.panel.firstResponder as? NSText)?.string == "")
        }

        @Test func tabPutsTheRestOfTheWordOnTheLine() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            await island.pointer.type("tim")
            island.pointer.press("\t", code: 48)
            await island.pointer.settle(0.05)
            let field = try #require(island.pointer.panel.firstResponder as? NSText)
            #expect(field.string == "timer ")
            // The next key goes on after it.
            await island.pointer.type("9")
            #expect(island.actions.line.text == "timer 9")
        }

        @Test func escapeEmptiesTheLineAndThenClosesTheIsland() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            await island.pointer.type("6*7")
            island.pointer.press("\u{1B}", code: 53)
            await island.pointer.settle()
            #expect(island.actions.line.text.isEmpty)
            #expect(island.controller.model.isExpanded)
            island.pointer.press("\u{1B}", code: 53)
            await island.until { !island.controller.model.isExpanded }
            #expect(!island.controller.model.isExpanded)
        }

        /// What is drawn, and read out, is the answer to what is on the line now.
        @Test func theAnswerInViewFollowsEveryKey() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            func shows(_ words: String) async -> Bool {
                for _ in 0..<40 {
                    if await island.pointer.spoken().contains(where: { $0.words.hasPrefix(words) }) { return true }
                    await island.pointer.settle(0.03)
                }
                return false
            }
            await island.pointer.type("6*7")
            #expect(await shows("42"))
            #expect(await shows("Copy 42"))
            await island.pointer.type("0")
            #expect(await shows("420"))
            // No pause between Escape and the next line.
            island.pointer.press("\u{1B}", code: 53)
            await island.pointer.type("3pm in tokyo")
            #expect(island.actions.line.text == "3pm in tokyo")
            let readings = island.actions.line.readings
            try #require(readings.count > 1)
            #expect(await shows("\(readings[0].answer), \(readings[0].reading)"))
            #expect(await shows("Copy \(readings[0].answer)"))
            island.pointer.press("\u{F701}", code: 125)
            #expect(await shows("\(readings[1].answer), \(readings[1].reading)"))
            #expect(await shows("Copy \(readings[1].answer)"))
        }

        /// The answer takes room from the words, and the end that is being typed stays in view.
        @Test func theCaretStaysInViewOnALongLine() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            let editor = try #require(island.pointer.panel.firstResponder as? NSTextView)
            let line = "1234567.89 + 98765432.10 * 12.5% - 250000 / 4 + 2^20"
            for (index, letter) in line.enumerated() {
                await island.pointer.type(String(letter))
                // The answer gets its new width after the key.
                await island.pointer.settle(0.03)
                // Blanks have no rectangle of their own.
                guard letter != " " else { continue }
                // What AppKit shows of the editor. On macOS 27 that is a little wider than the field.
                let shown = try #require(editor.superview)
                let place = shown.convert(shown.bounds, to: nil)
                let last = island.pointer.panel.convertFromScreen(editor.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil))
                #expect(last.width > 1 && last.minX >= place.minX && last.maxX <= place.maxX + 1, "after \(line.prefix(index + 1)): \(last) in \(place)")
            }
        }

        /// A line that was left for a moment is there again, to be typed over or gone on with.
        @Test func aLineThatWasLeftIsThereToBeTypedOver() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            await island.pointer.type("12 * 4")
            #expect((island.pointer.panel.firstResponder as? NSText)?.selectedRange == NSRange(location: 6, length: 0))
            island.controller.send(.command(.collapse))
            await island.pointer.settle(0.4)
            try await open(island)
            #expect(island.actions.line.text == "12 * 4")
            #expect((island.pointer.panel.firstResponder as? NSText)?.selectedRange == NSRange(location: 0, length: 6))
            await island.pointer.type("7")
            #expect(island.actions.line.text == "7")
        }

        @Test func pastedTextIsKnownAsSuch() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            let editor = try #require(island.pointer.panel.firstResponder as? NSTextView)
            editor.insertText("deploy", replacementRange: editor.selectedRange())
            await island.pointer.settle()
            #expect(island.actions.line.text == "deploy")
            #expect(island.actions.line.typing.holdsPaste)
        }

        /// An input method puts a whole word in place of the keys typed for it. That is typing.
        @Test func aWordFromAnInputMethodIsTyped() async throws {
            let island = PointedIsland()
            defer { island.close() }
            try await open(island)
            let editor = try #require(island.pointer.panel.firstResponder as? NSTextView)
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(island.actions.line.text == "nihao")
            #expect(!island.actions.line.typing.holdsPaste)
            editor.insertText("你好", replacementRange: editor.markedRange())
            await island.pointer.settle()
            #expect(island.actions.line.text == "你好")
            #expect(!island.actions.line.typing.holdsPaste)
        }

        /// Opening with the pointer takes no keys, and neither does coming back to the page the island was closed on.
        @Test func onlyAskingForTheLineTakesTheKeys() async {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.send(.openLine)
            island.controller.send(.command(.collapse))
            var claims = 0
            island.controller.onKeyboardFocus = { if $0 { claims += 1 } }
            island.controller.send(.pointerEntered)
            island.controller.send(.pointerRested)
            #expect(island.controller.model.expansion.page == .home)
            await island.pointer.settle(0.3)
            #expect(claims == 0)
            #expect(!(island.pointer.panel.firstResponder is NSText))
        }
    }
}
