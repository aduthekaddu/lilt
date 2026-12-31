import AppKit
import LiltCore

/// Does what the quick line understood, says on the island what it did, and takes it back. It keeps the user's snippets
/// and commands and the tape of answers in one file that only the user can read.
@MainActor
final class QuickLineSource: ActionHandling {
    static let source = "line"
    private static let receiptID: ActivityID = "line"
    private static let undoAction = "undo", stopAction = "stop", copyAction = "copy"

    /// What of Lilt a line can reach.
    struct Reach {
        var timers: TimerSource
        var keepAwake: KeepAwakeSource
        var clipboard: ClipboardSource
        var send: (IslandEvent) -> Void
        var model: () -> IslandModel
        var media: (MediaCommand) -> Void
        var openSettings: () -> Void
    }

    let line: QuickLine
    private let host: ActivityHost
    private let reach: Reach
    private let file: URL
    private let pasteboard: NSPasteboard
    private let appList: LineApps
    private let openFile: (URL) -> Void
    private var apps: [LineContext.Place] = []
    private var numbers: (locale: Locale, numbers: LineNumbers)?
    /// Takes the last act back. False when that is no longer possible.
    private var undoing: (() -> Bool)?
    private var runs: [ActivityID: LineRun] = [:]
    private var runCount = 0
    /// The file is there and could not be read. It is put aside before anything takes its place.
    private var isUnreadable = false

    var book: LineBook { line.book }

    init(line: QuickLine, host: ActivityHost, reach: Reach,
         file: URL = ClipboardSource.storageDirectory(bundleID: Bundle.main.bundleIdentifier).appendingPathComponent("quick-line.json"),
         pasteboard: NSPasteboard = .general, apps: LineApps = LineApps(),
         openFile: @escaping (URL) -> Void = { url in
             if url.pathExtension == "app" {
                 NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
             } else {
                 NSWorkspace.shared.open(url)
             }
         }) {
        self.line = line
        self.host = host
        self.reach = reach
        self.file = file
        self.pasteboard = pasteboard
        self.openFile = openFile
        appList = apps
        let data = try? Data(contentsOf: file)
        let book = data.flatMap { try? JSONDecoder().decode(LineBook.self, from: $0) }
        isUnreadable = book == nil && FileManager.default.fileExists(atPath: file.path)
        line.show(book ?? LineBook())
        line.gather = { [weak self] in self?.context() ?? LineContext(now: Date(), calendar: .current) }
        line.perform = { [weak self] in self?.perform($0, $1) }
        line.remember = { [weak self] entry in self?.change { $0.remember(entry) } }
        line.opened = { [weak self] in self?.listApps() }
    }

    // MARK: The book

    /// Changes what is kept, and saves it. False when it could not be saved; it is then kept until Lilt quits.
    @discardableResult
    func change(_ edit: (inout LineBook) -> Void) -> Bool {
        var book = book
        edit(&book)
        guard book != self.book else { return true }
        line.show(book)
        guard let data = try? JSONEncoder().encode(book) else { return false }
        if isUnreadable {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable.json")
            guard rename(file.path, aside.path) == 0 || errno == ENOENT else { return false }
            isUnreadable = false
        }
        return ClipboardSource.write(data, to: file)
    }

    // MARK: Context

    private func listApps() {
        appList.list { [weak self] apps in
            guard let self, apps != self.apps else { return }
            self.apps = apps
            self.line.readAgain()
        }
    }

    private func context() -> LineContext {
        // Months and years are typed the way they are on this calendar, also where the Mac shows another one.
        var calendar = Calendar(identifier: .gregorian)
        let locale = Locale.current
        calendar.locale = locale
        if numbers?.locale != locale { numbers = (locale, LineNumbers(locale: locale)) }
        var context = LineContext(now: Date(), calendar: calendar, numbers: numbers?.numbers)
        context.lastAnswer = book.lastAnswer(context.numbers)
        let model = reach.model()
        context.apps = apps
        context.snippets = book.snippets.filter { !$0.name.isEmpty && !$0.text.isEmpty }
        context.commands = book.commands.filter { !$0.name.isEmpty && !$0.script.allSatisfy(\.isWhitespace) }
        context.mayRunCommands = !line.typing.holdsPaste
        context.pages = PageLabel.labels(for: model).map { .init(title: $0.title, page: $0.page) }
        context.isAwake = reach.keepAwake.isActive
        context.keepsNotes = model.activities[IslandModel.clipboardID] != nil
        context.clips = context.keepsNotes ? reach.clipboard.content.items : []
        context.undo = undoing == nil ? nil : line.undoName
        for activity in model.activities.ranked {
            switch activity.content {
            case .timer(let timer) where !timer.isFinished && !timer.isStopped:
                context.timers.append(.init(id: activity.id, label: timer.label, isRunning: { if case .running = timer.phase { true } else { false } }()))
            case .nowPlaying(let music): context.isPlaying = music.isPlaying
            case .shelf(let shelf): context.files = shelf.items.filter(\.isAvailable).map { .init(name: $0.name, path: $0.path) }
            default: break
            }
        }
        return context
    }

    // MARK: Acts

    /// Does it, and returns why not where it cannot. The island closes first: the keyboard goes back to the app in front,
    /// and what the act has to show is on the closed island.
    private func perform(_ reading: LineReading, _ act: LineAct) -> String? {
        switch act {
        case .none, .complete:
            return nil

        case .copy(let text, let shown):
            guard copy(text) else { return "Could not copy" }
            finish()
            receipt(shown, "Copied", symbol: "doc.on.doc.fill")

        case .startTimer(let seconds, let label):
            guard room else { return "\(TimerLedger.maximumTimers) timers are the most" }
            finish()
            timerStarted(reach.timers.startTimer(duration: seconds, label: label), label)

        case .focus(let seconds):
            guard room else { return "\(TimerLedger.maximumTimers) timers are the most" }
            finish()
            timerStarted(reach.timers.startFocus(FocusSession(focusDuration: seconds)), "Focus")

        case .toggleTimer(let id):
            finish()
            reach.timers.toggle(id)
            offerUndo("that") { [timers = reach.timers] in
                guard timers.owns(id) else { return false }
                timers.toggle(id)
                return true
            }

        case .addTime(let id, let seconds):
            finish()
            reach.timers.extend(id, by: seconds)
            offerUndo(nil)

        case .stopTimer(let id):
            finish()
            guard reach.timers.cancel(id) else { return nil }
            offerUndo("the stopped timer") { [timers = reach.timers] in
                // It is on offer for a few seconds, and gone from the island after that.
                guard timers.owns(id) else { return false }
                timers.undo()
                return true
            }

        case .stayAwake(let duration):
            let before = reach.keepAwake.state
            finish()
            reach.keepAwake.startAwake(duration: duration)
            offerUndo("Stay Awake") { [weak self] in self?.restoreAwake(before) ?? false }

        case .letSleep:
            let before = reach.keepAwake.state
            finish()
            reach.keepAwake.stopAwake()
            receipt("The display may sleep", "Stay Awake is off", symbol: "moon.zzz.fill", undo: "turning off Stay Awake") { [weak self] in
                self?.restoreAwake(before) ?? false
            }

        case .media(let command):
            finish()
            reach.media(command == .next ? .next : command == .previous ? .previous : .togglePlayPause)
            offerUndo(nil)

        case .note(let text):
            let before = reach.clipboard.content.scratchpad
            let after = before.isEmpty || before.hasSuffix("\n") ? before + text : before + "\n" + text
            reach.clipboard.updateScratchpad(after)
            guard reach.clipboard.content.scratchpad == after else { return "Your note is full" }
            finish()
            receipt(LineReader.oneLine(text), "Added to your note", symbol: "note.text", undo: "that note") { [clipboard = reach.clipboard] in
                // Only what this added is taken back, and only if nothing was written after it.
                guard clipboard.content.scratchpad == after else { return false }
                clipboard.updateScratchpad(before)
                return true
            }

        case .copySnippet(let snippet):
            guard copy(snippet.text) else { return "Could not copy" }
            finish()
            receipt(LineReader.oneLine(snippet.text), "Copied \(snippet.name)", symbol: "text.quote")

        case .saveSnippet(let snippet):
            var old: LineSnippet?
            guard change({ old = $0.keep(snippet) }) else { return "Could not save it" }
            finish()
            receipt(snippet.name, old == nil ? "Snippet saved" : "Snippet replaced", symbol: "text.quote", undo: "saving \(snippet.name)") { [weak self] in
                self?.change { book in
                    book.snippets.removeAll { $0.id == snippet.id }
                    if let old { book.keep(old) }
                } ?? false
            }

        case .run(let command, let words):
            // The reading came from typed keys alone. Asked again here, where it counts.
            guard !line.typing.holdsPaste else { return "Not from pasted text" }
            finish()
            run(command, words)
            offerUndo(nil)

        case .open(let path):
            guard FileManager.default.fileExists(atPath: path) else { return "It is not there any more" }
            finish()
            openFile(URL(fileURLWithPath: path))
            offerUndo(nil)

        case .show(let page):
            reach.send(.selectPage(page))

        case .settings:
            finish()
            reach.openSettings()

        case .copyClip(let id):
            guard reach.clipboard.copy(id) else { return "Could not copy" }
            finish()
            receipt(reading.answer, "Copied", symbol: "doc.on.clipboard")

        case .undo:
            guard let undoing else { return "Nothing to undo" }
            offerUndo(nil)
            guard undoing() else { return "Too late to undo" }
            host.end(Self.receiptID)
            finish()
        }
        return nil
    }

    private var room: Bool { reach.timers.hasRoom }

    /// The line is done with. A pinned island stays open, ready for the next one.
    private func finish() {
        if !reach.model().isPinned { reach.send(.command(.collapse)) }
    }

    private func copy(_ text: String) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return false }
        SoundEngine.shared.play(.drop)
        return true
    }

    /// A new timer peeks by itself.
    private func timerStarted(_ id: ActivityID?, _ label: String) {
        guard let id else { return }
        offerUndo("the \(label) timer") { [timers = reach.timers] in timers.cancel(id) }
    }

    private func restoreAwake(_ state: KeepAwakeState) -> Bool {
        if state.isActive {
            guard state.endsAt.map({ $0 > Date() }) ?? true else { return false }
            reach.keepAwake.startAwake(duration: state.endsAt?.timeIntervalSinceNow)
        } else {
            reach.keepAwake.stopAwake()
        }
        return true
    }

    // MARK: Receipts

    private func offerUndo(_ name: String?, _ undo: (() -> Bool)? = nil) {
        undoing = undo
        line.show(undoName: name)
        // The one before cannot be undone any more.
        if host.activity(Self.receiptID) != nil { host.end(Self.receiptID) }
    }

    /// Says on the closed island what was done, with Undo where there is one.
    private func receipt(_ title: String, _ subtitle: String, symbol: String, undo name: String? = nil, _ undo: (() -> Bool)? = nil) {
        offerUndo(name, undo)
        let actions = undo == nil ? [] : [ActivityAction(id: Self.undoAction, title: "Undo", symbol: "arrow.uturn.backward")]
        let peek = reach.model().behavior.peekDuration
        host.upsert(Activity(id: Self.receiptID, source: Self.source, priority: .active,
                             content: .generic(GenericContent(title: title, subtitle: subtitle, symbol: symbol, actions: actions)),
                             startedAt: Date(), expiresAt: Date() + (undo == nil ? peek : peek + 3)), alert: true)
    }

    func perform(_ action: String, on id: ActivityID) {
        switch action {
        case Self.undoAction:
            guard let undoing else { return }
            offerUndo(nil)
            if !undoing() { receipt("Too late to undo", "Something changed since", symbol: "exclamationmark.triangle.fill") }
        case Self.stopAction:
            runs[id]?.stop()
        case Self.copyAction:
            if let output = runs[id]?.output, copy(output) { dismiss(id) }
        default: break
        }
    }

    func dismiss(_ id: ActivityID) {
        // A command that still runs goes on without its place on the island.
        if runs[id]?.isRunning != true { runs[id] = nil }
        host.end(id)
    }

    // MARK: Commands

    /// Runs one of the user's commands in their own shell, and shows on the island that it runs and how it ended.
    private func run(_ command: LineCommand, _ words: [String]) {
        runs = runs.filter { $0.value.isRunning || host.activity($0.key) != nil }
        runCount += 1
        let id = ActivityID("line.run.\(runCount)")
        let running = Activity(id: id, source: Self.source, priority: .active, content: .generic(GenericContent(
            title: command.name, subtitle: "Running", symbol: "terminal.fill",
            actions: [ActivityAction(id: Self.stopAction, title: "Stop", symbol: "stop.fill")])), startedAt: Date())
        guard let run = LineRun(command, words: words, onEnd: { [weak self] run, end, duration in
            guard let self, self.runs[id] === run, self.host.activity(id) != nil else { return }
            self.host.upsert(Self.result(of: running, end: end, after: duration, output: run.output), alert: true)
        }) else {
            return receipt(command.name, "Could not start", symbol: "xmark.circle.fill")
        }
        runs[id] = run
        host.upsert(running, alert: false)
    }

    /// The last line a command wrote says more than that it is done.
    static func result(of running: Activity, end: ProcessEnd, after duration: TimeInterval, output: String?, now: Date = Date()) -> Activity {
        var result = CommandRun.result(of: running, end: end, after: duration, now: now)
        guard case .generic(var content) = result.content, let output,
              let last = output.split(whereSeparator: \.isNewline).last(where: { !$0.allSatisfy(\.isWhitespace) }) else { return result }
        if end == .exited(0) { content.subtitle = LineReader.oneLine(String(last)) }
        content.actions = [ActivityAction(id: copyAction, title: "Copy Output", symbol: "doc.on.doc")]
        result.content = .generic(content)
        return result
    }
}

/// A command while it runs. What it writes goes to a file without a name, so it is never held up and nothing is left behind.
@MainActor
final class LineRun {
    private let process = Process()
    private let written: FileHandle
    private(set) var isRunning = true
    /// What it wrote, up to a size worth copying. Nil if it wrote nothing.
    private(set) var output: String?
    private static let mostOutput = 200_000

    init?(_ command: LineCommand, words: [String], shell: String = LineRun.userShell,
          onEnd: @escaping @MainActor (LineRun, ProcessEnd, TimeInterval) -> Void) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-run-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let written = FileHandle(forUpdatingAtPath: path.path) else { return nil }
        // Only the two open handles keep it from here on.
        try? FileManager.default.removeItem(at: path)
        self.written = written
        process.executableURL = URL(fileURLWithPath: shell)
        // The words are the script's arguments. Nothing in them is read as a command.
        process.arguments = ["-l", "-c", command.script(takes: !words.isEmpty), command.name] + words
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = written
        process.standardError = written
        let started = ContinuousClock.now
        process.terminationHandler = { [weak self] process in
            let end: ProcessEnd = process.terminationReason == .exit ? .exited(process.terminationStatus) : .signaled(process.terminationStatus)
            let duration = (ContinuousClock.now - started) / .seconds(1)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isRunning = false
                    self.readOutput()
                    onEnd(self, end, duration)
                }
            }
        }
        guard (try? process.run()) != nil else { return nil }
    }

    /// Asks the command to stop, with everything it started if they are a group of their own.
    func stop() {
        guard isRunning else { return }
        let id = process.processIdentifier
        if getpgid(id) == id { kill(-id, SIGTERM) } else { process.terminate() }
    }

    private func readOutput() {
        guard let end = try? written.seekToEnd(), end > 0 else { return }
        // The end of a long log is the part worth having.
        try? written.seek(toOffset: end > UInt64(Self.mostOutput) ? end - UInt64(Self.mostOutput) : 0)
        guard let data = try? written.readToEnd() else { return }
        // Colours and other codes for a terminal are no words.
        let text = String(decoding: data, as: UTF8.self).replacing(#/\u{1B}\[[0-9;?]*[ -/]*[@-~]/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        output = text.isEmpty ? nil : text
    }

    /// The user's login shell where it reads scripts the way sh does. fish and others do not.
    nonisolated static var userShell: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return ["zsh", "bash", "sh", "ksh", "dash"].contains(URL(fileURLWithPath: shell).lastPathComponent) ? shell : "/bin/zsh"
    }
}
