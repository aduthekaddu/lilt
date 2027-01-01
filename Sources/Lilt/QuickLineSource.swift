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
    private let appList: LineApps
    private let openFile: (URL) -> Void
    private var apps: [LineContext.Place] = []
    private var numbers: (locale: Locale, numbers: LineNumbers)?
    /// Takes the last act back. False when that is no longer possible.
    private var undoing: (() -> Bool)?
    private var offeredAt = Date.distantPast
    /// Later than this an Undo would be a surprise.
    private static let undoDuration: TimeInterval = 600
    private var runs: [ActivityID: LineRun] = [:]
    private var runCount = 0
    /// The file is there and could not be read. It is put aside before anything takes its place.
    private var isUnreadable = false

    var book: LineBook { line.book }

    init(line: QuickLine, host: ActivityHost, reach: Reach,
         file: URL = ClipboardSource.storageDirectory(bundleID: Bundle.main.bundleIdentifier).appendingPathComponent("quick-line.json"),
         apps: LineApps = LineApps(),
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
        self.openFile = openFile
        appList = apps
        let book = Self.read(file).flatMap { try? JSONDecoder().decode(LineBook.self, from: $0) }
        isUnreadable = book == nil && FileManager.default.fileExists(atPath: file.path)
        line.show(book ?? LineBook())
        line.gather = { [weak self] in self?.context() ?? LineContext(now: Date(), calendar: .current) }
        line.perform = { [weak self] in self?.perform($0, $1) }
        line.remember = { [weak self] entry in self?.change { $0.remember(entry) } }
        line.opened = { [weak self] in
            self?.listApps()
            self?.forgetOldUndo()
        }
    }

    // MARK: The book

    /// The most that is saved, and so the most that is read.
    static let maximumBookSize = 10_000_000

    /// Nil for anything but a file of a size that snippets have. A pipe or a disk image in its place would hold up the launch.
    private static func read(_ file: URL) -> Data? {
        let file = file.resolvingSymlinksInPath()
        guard let found = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), found.isRegularFile == true, found.fileSize ?? 0 <= maximumBookSize else { return nil }
        // A copy that came back from somewhere else can be open to others.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return try? Data(contentsOf: file)
    }

    /// Changes what is kept, and saves it. False when it could not be saved; it is then kept until Lilt quits.
    /// What would make the book too large to read again changes nothing.
    @discardableResult
    func change(_ edit: (inout LineBook) -> Void) -> Bool {
        var book = book
        edit(&book)
        guard book != self.book else { return true }
        guard let data = try? JSONEncoder().encode(book), data.count <= Self.maximumBookSize else { return false }
        line.show(book)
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
        context.runs = line.runs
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
            guard reach.clipboard.copyOwn(text) else { return "Could not copy" }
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
            let after = phase(id)
            offerUndo("that") { [weak self, timers = reach.timers] in
                // A timer that was touched since is as the user wants it.
                guard let after, self?.phase(id) == after else { return false }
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
            offerUndo("the stopped timer") { [weak self, timers = reach.timers] in
                // It is on offer for a few seconds, and gone from the island after that.
                guard case .stopped? = self?.phase(id) else { return false }
                timers.undo()
                return true
            }

        case .stayAwake(let duration):
            let before = reach.keepAwake.state
            finish()
            reach.keepAwake.startAwake(duration: duration)
            let after = reach.keepAwake.state
            offerUndo("Stay Awake") { [weak self] in self?.restoreAwake(before, after: after) ?? false }

        case .letSleep:
            let before = reach.keepAwake.state
            finish()
            reach.keepAwake.stopAwake()
            let after = reach.keepAwake.state
            receipt("The display may sleep", "Stay Awake is off", symbol: "moon.zzz.fill", undo: "turning off Stay Awake") { [weak self] in
                self?.restoreAwake(before, after: after) ?? false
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
            guard reach.clipboard.copyOwn(snippet.text) else { return "Could not copy" }
            finish()
            // Its name and not its text: the closed island is there for everyone who sees the screen.
            receipt(snippet.name, "Copied", symbol: "text.quote")

        case .saveSnippet(let snippet):
            var old: LineSnippet?
            guard change({ old = $0.keep(snippet) }) else { return "Could not save it" }
            finish()
            receipt(snippet.name, old == nil ? "Snippet saved" : "Snippet replaced", symbol: "text.quote", undo: "saving \(snippet.name)") { [weak self] in
                guard let self, self.book.snippets.contains(snippet) else { return false }
                return self.change { book in
                    if let old { book.keep(old) } else { book.snippets.removeAll { $0.id == snippet.id } }
                }
            }

        case .run(let command, let words):
            // The reading came from typed keys alone. Asked again here, where it counts.
            guard !line.typing.holdsPaste else { return "Not from pasted text" }
            guard words.isEmpty || command.takesWords else { return "It takes no words" }
            finish()
            offerUndo(nil)
            run(command, words)

        case .stopRun(let id):
            guard let run = runs[id], run.isRunning else { return "It is not running any more" }
            let isHidden = host.activity(id) == nil, name = line.runs.first { $0.id == id }?.name ?? ""
            finish()
            run.stop()
            if isHidden { receipt(name, "Stopped", symbol: "stop.fill") }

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
            receipt("Clip copied", reading.reading, symbol: "doc.on.clipboard")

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

    private func phase(_ id: ActivityID) -> TimerContent.Phase? {
        if case .timer(let timer)? = host.activity(id)?.content { timer.phase } else { nil }
    }

    /// A new timer peeks by itself.
    private func timerStarted(_ id: ActivityID?, _ label: String) {
        guard let id else { return }
        offerUndo("the \(label) timer") { [timers = reach.timers] in timers.cancel(id) }
    }

    private func restoreAwake(_ state: KeepAwakeState, after: KeepAwakeState) -> Bool {
        guard reach.keepAwake.state == after else { return false }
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
        offeredAt = Date()
        line.show(undoName: name)
        // The one before cannot be undone any more.
        if host.activity(Self.receiptID) != nil { host.end(Self.receiptID) }
    }

    private func forgetOldUndo() {
        guard undoing != nil, !(0...Self.undoDuration).contains(Date().timeIntervalSince(offeredAt)) else { return }
        undoing = nil
        line.show(undoName: nil)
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
            if let output = runs[id]?.output, reach.clipboard.copyOwn(output) { dismiss(id) }
        default: break
        }
    }

    func dismiss(_ id: ActivityID) {
        // A command that still runs goes on without its place on the island. The line can stop it.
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
            guard let self, self.runs[id] === run else { return }
            self.line.show(self.line.runs.filter { $0.id != id })
            guard self.host.activity(id) != nil else {
                self.runs[id] = nil
                return
            }
            self.host.upsert(Self.result(of: running, end: end, after: duration, output: run.output, isShown: command.showsOutput, wroteTooMuch: run.wroteTooMuch), alert: true)
        }) else {
            return receipt(command.name, "Could not start", symbol: "xmark.circle.fill")
        }
        runs[id] = run
        line.show([LineContext.Run(id: id, name: command.name)] + line.runs)
        host.upsert(running, alert: false)
    }

    /// Says how a command ended. What it wrote can be anything, a key too, so it is on the closed island only where the user asked for that.
    static func result(of running: Activity, end: ProcessEnd, after duration: TimeInterval, output: String?, isShown: Bool, wroteTooMuch: Bool = false, now: Date = Date()) -> Activity {
        var result = CommandRun.result(of: running, end: end, after: duration, now: now)
        guard case .generic(var content) = result.content, let output else { return result }
        if wroteTooMuch {
            content.subtitle = "Stopped, it wrote too much"
        } else if isShown, end == .exited(0), let last = LineOutput.lastLine(of: output) {
            content.subtitle = last
        }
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
    private(set) var wroteTooMuch = false
    /// When it was asked to stop.
    private var askedAt: ContinuousClock.Instant?
    private static let mostOutput = 200_000
    private let mostWritten: Int64
    private let watchEvery: TimeInterval
    /// Until the next look at the file: short while it grows fast.
    private var pause = 0.05
    private var lastSize: Int64 = 0
    /// Tells of writing. A command that writes nothing wakes nobody.
    private var watch: DispatchSourceFileSystemObject?
    /// The command and what it started, as the system knows them.
    private var group: pid_t = 0
    /// The commands that are done and left a program behind, which can still write.
    private static var left: [LineRun] = []

    init?(_ command: LineCommand, words: [String], shell: String = LineRun.userShell, mostWritten: Int64 = 100_000_000, watchEvery: TimeInterval = 2,
          onEnd: @escaping @MainActor (LineRun, ProcessEnd, TimeInterval) -> Void) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-run-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let written = FileHandle(forUpdatingAtPath: path.path) else { return nil }
        // Only the two open handles keep it from here on.
        try? FileManager.default.removeItem(at: path)
        self.written = written
        self.mostWritten = mostWritten
        self.watchEvery = watchEvery
        Self.left.removeAll { !$0.hasLeft }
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
                    // One that wrote too much was read when it did.
                    if !self.wroteTooMuch { self.readOutput() }
                    if self.hasLeft { Self.left.append(self) }
                    onEnd(self, end, duration)
                }
            }
        }
        guard (try? process.run()) != nil else { return nil }
        let id = process.processIdentifier
        if getpgid(id) == id { group = id }
        watchTheFile()
    }

    deinit { watch?.cancel() }

    /// Nobody sees the file, so nobody would see it fill the disk.
    private func watchTheFile() {
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: written.fileDescriptor, eventMask: [.write, .extend], queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let watch = self.watch else { return }
                self.checkSize()
                // One that writes a little all the time is looked at now and then, and one that pours it out at once again.
                let size = self.size
                self.pause = size - self.lastSize > self.mostWritten / 20 ? 0.05 : min(self.pause * 2, self.watchEvery)
                self.lastSize = size
                watch.suspend()
                DispatchQueue.main.asyncAfter(deadline: .now() + self.pause) { watch.resume() }
            }
        }
        // The file has to be open for as long as it is watched.
        watch.setCancelHandler { [written] in withExtendedLifetime(written) {} }
        self.watch = watch
        watch.resume()
    }

    private func checkSize() {
        if !isRunning, !hasLeft { return Self.left.removeAll { $0 === self } }
        guard size > mostWritten else { return }
        if isRunning, !wroteTooMuch {
            wroteTooMuch = true
            readOutput()
            stop()
        } else {
            // A program that was left behind, or a command that does not listen. It goes on, and the disk is free again.
            try? written.truncate(atOffset: 0)
        }
    }

    /// What the file takes on the disk.
    var size: Int64 {
        var found = stat()
        return fstat(written.fileDescriptor, &found) == 0 ? Int64(found.st_blocks) * 512 : 0
    }

    /// The command is done and something it started is not.
    var hasLeft: Bool { !isRunning && group != 0 && kill(-group, 0) == 0 }

    /// Asks the command to stop, with everything it started if they are a group of their own. One that has not listened is
    /// ended the next time. A double click is no next time: the command may be putting things in order.
    func stop() {
        guard isRunning, process.isRunning else { return }
        let id = group != 0 ? -group : process.processIdentifier
        if let askedAt {
            if ContinuousClock.now - askedAt > .seconds(2) { kill(id, SIGKILL) }
        } else {
            askedAt = .now
            kill(id, SIGTERM)
        }
    }

    /// Keeps the end of what was written, and empties the file.
    private func readOutput() {
        defer { try? written.truncate(atOffset: 0) }
        var found = stat()
        guard fstat(written.fileDescriptor, &found) == 0, found.st_size > 0 else { return }
        // The end of a long log is the part worth having. The command may still write, and its place in the file is not moved.
        let count = min(Int(found.st_size), Self.mostOutput), start = found.st_size - off_t(count)
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { pread(written.fileDescriptor, $0.baseAddress, count, start) }
        guard read > 0 else { return }
        let text = LineOutput.plain(String(decoding: data.prefix(read), as: UTF8.self))
        output = text.isEmpty ? nil : text
    }

    /// The user's login shell where it reads scripts the way sh does. fish and others do not.
    nonisolated static var userShell: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return ["zsh", "bash", "sh", "ksh", "dash"].contains(URL(fileURLWithPath: shell).lastPathComponent) ? shell : "/bin/zsh"
    }
}
