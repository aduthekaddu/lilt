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
        // What a link leads to is somebody's own, and stays as open as it is.
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil, file = file.resolvingSymlinksInPath()
        guard let found = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), found.isRegularFile == true, found.fileSize ?? 0 <= maximumBookSize else { return nil }
        // A copy that came back from somewhere else can be open to others.
        if !isLink { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        return try? Data(contentsOf: file)
    }

    /// Each unreadable book keeps its own name, even if another copy appears during the move.
    private func putAside() -> Bool {
        let name = file.deletingPathExtension().appendingPathExtension("unreadable.json").lastPathComponent
        for number in 1...10_000 {
            let aside = file.deletingLastPathComponent().appendingPathComponent(FileNaming.numbered(name, number))
            if renamex_np(file.path, aside.path, UInt32(RENAME_EXCL)) == 0 || errno == ENOENT { return true }
            if errno != EEXIST { return false }
        }
        return false
    }

    /// Changes what is kept, and saves it. False when it could not be saved; it is then kept until Lilt quits.
    /// What would make the book too large to read again changes nothing.
    @discardableResult
    func change(_ edit: (inout LineBook) -> Void) -> Bool {
        var book = book
        edit(&book)
        guard book != self.book || line.bookError == .unsaved else { return true }
        guard let data = try? JSONEncoder().encode(book), data.count <= Self.maximumBookSize else {
            if line.bookError != .unsaved { line.bookError = .tooLarge }
            return false
        }
        line.show(book)
        if isUnreadable {
            guard putAside() else {
                line.bookError = .unsaved
                return false
            }
            isUnreadable = false
        }
        let saved = ClipboardSource.write(data, to: file)
        line.bookError = saved ? nil : .unsaved
        return saved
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
        if let part = act.part, !isOn(part) { return "\(part.title) is off in Settings" }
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
            finish()
            run.stop()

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

    private func isOn(_ part: LiltPart) -> Bool { reach.model().behavior.toolbox.isOn(part) }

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
        guard isOn(.stayAwake), reach.keepAwake.state == after else { return false }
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
        if runs[id]?.hasProcesses != true { runs[id] = nil }
        host.end(id)
    }

    // MARK: Commands

    /// Nobody could stop or read them once Lilt is gone. They share one short wait. What a command left running on purpose
    /// when it ended goes on.
    func shutdown() {
        let active = runs.values.filter(\.isRunning)
        for run in active { run.signal(SIGTERM) }
        let deadline = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < deadline && active.contains(where: { $0.hasProcesses }) { usleep(5_000) }
        for run in active { run.signal(SIGKILL) }
    }

    /// Runs one of the user's commands in their own shell, and shows on the island that it runs and how it ended.
    private func run(_ command: LineCommand, _ words: [String]) {
        runs = runs.filter { $0.value.hasProcesses || host.activity($0.key) != nil }
        runCount += 1
        let id = ActivityID("line.run.\(runCount)")
        let running = Activity(id: id, source: Self.source, priority: .active, content: .generic(GenericContent(
            title: command.name, subtitle: "Running", symbol: "terminal.fill",
            actions: [ActivityAction(id: Self.stopAction, title: "Stop", symbol: "stop.fill")])), startedAt: Date())
        guard let run = LineRun(command, words: words, onStop: { [weak self] phase in
            guard let self, let index = self.line.runs.firstIndex(where: { $0.id == id }) else { return }
            var commands = self.line.runs
            commands[index].phase = phase
            self.line.show(commands)
            if !self.line.text.isEmpty { self.line.readAgain() }
            // A command dismissed earlier comes back with its own Stop action and eventual result.
            var activity = running
            let actions = phase == .canForceStop ? [ActivityAction(id: Self.stopAction, title: "Force Stop", symbol: "stop.fill", role: .destructive)] : []
            activity.content = .generic(GenericContent(title: command.name, subtitle: "Stopping", symbol: "terminal.fill", actions: actions))
            self.host.upsert(activity, alert: true)
        }, onEnd: { [weak self] run, end, duration in
            guard let self, self.runs[id] === run else { return }
            self.line.show(self.line.runs.filter { $0.id != id })
            guard self.host.activity(id) != nil else {
                if !run.hasLeft { self.runs[id] = nil }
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

/// A pipe keeps even a program that outlives Lilt from filling the disk with its output.
@MainActor
final class LineRun {
    private let process = Process()
    private let pipe = Pipe()
    private var watch: DispatchSourceRead?
    private var tail = Data()
    private var written: Int64 = 0
    private static let mostOutput = 200_000
    private let mostWritten: Int64
    private var group: pid_t = 0
    private var phase: LineContext.Run.Phase = .running
    private let onStop: @MainActor (LineContext.Run.Phase) -> Void
    private(set) var isRunning = true
    private(set) var output: String?
    private(set) var wroteTooMuch = false

    init?(_ command: LineCommand, words: [String], shell: String = LineRun.userShell, mostWritten: Int64 = 100_000_000,
          onStop: @escaping @MainActor (LineContext.Run.Phase) -> Void = { _ in },
          onEnd: @escaping @MainActor (LineRun, ProcessEnd, TimeInterval) -> Void) {
        guard words.isEmpty || command.takesWords else { return nil }
        self.mostWritten = mostWritten
        self.onStop = onStop
        let reader = pipe.fileHandleForReading
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        process.executableURL = URL(fileURLWithPath: shell)
        // The words are the script's arguments. Nothing in them is read as a command.
        process.arguments = ["-l", "-c", command.script(takes: !words.isEmpty), command.name] + words
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let started = ContinuousClock.now
        process.terminationHandler = { [weak self] process in
            let end: ProcessEnd = process.terminationReason == .exit ? .exited(process.terminationStatus) : .signaled(process.terminationStatus)
            let duration = (ContinuousClock.now - started) / .seconds(1)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Read the bytes still in the pipe without waiting for any background programs to close it.
                    self.drain()
                    self.isRunning = false
                    if !self.wroteTooMuch { self.keepOutput() }
                    if !self.hasLeft { self.group = 0 }
                    onEnd(self, end, duration)
                }
            }
        }
        guard (try? process.run()) != nil else { return nil }
        let id = process.processIdentifier
        if id > 1, getpgid(id) == id || kill(-id, 0) == 0 { group = id }
        let watch = DispatchSource.makeReadSource(fileDescriptor: reader.fileDescriptor, queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.drain() }
        }
        watch.setCancelHandler { [reader] in try? reader.close() }
        self.watch = watch
        watch.resume()
    }

    deinit { watch?.cancel() }

    /// Yield to the island even when a command writes without pause. Keep only the end of a long log.
    private func drain() {
        guard let watch, !watch.isCancelled else { return }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        for _ in 0..<16 {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(pipe.fileHandleForReading.fileDescriptor, $0.baseAddress, $0.count) }
            if count == 0 { watch.cancel() }
            guard count > 0 else { return }
            guard isRunning, !wroteTooMuch else { continue }
            written += Int64(count)
            tail.append(contentsOf: buffer.prefix(count))
            if tail.count > Self.mostOutput { tail.removeFirst(tail.count - Self.mostOutput) }
            if written > mostWritten {
                wroteTooMuch = true
                keepOutput()
                stop()
            }
        }
    }

    private func keepOutput() {
        let text = LineOutput.plain(String(decoding: tail, as: UTF8.self))
        output = text.isEmpty ? nil : text
        tail = Data()
    }

    /// A command that has finished can leave programs in its group.
    var hasLeft: Bool { !isRunning && hasProcesses }

    var hasProcesses: Bool {
        group != 0 ? kill(-group, 0) == 0 : process.isRunning
    }

    /// Only signal a group of our own. Otherwise stop just the process Lilt started.
    func signal(_ signal: Int32) {
        if group != 0 {
            if kill(-group, signal) != 0, errno == ESRCH { group = 0 }
        } else if process.isRunning, process.processIdentifier > 1 {
            kill(process.processIdentifier, signal)
        }
    }

    /// A second press can force the command to end only after two seconds.
    func stop() {
        guard isRunning, process.isRunning else { return }
        switch phase {
        case .running:
            signal(SIGTERM)
            phase = .stopping
            onStop(phase)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.isRunning, self.process.isRunning else { return }
                self.phase = .canForceStop
                self.onStop(self.phase)
            }
        case .stopping: break
        case .canForceStop:
            signal(SIGKILL)
            phase = .stopping
            onStop(phase)
        }
    }

    /// The user's login shell where it reads scripts the way sh does. fish and others do not.
    nonisolated static var userShell: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return ["zsh", "bash", "sh", "ksh", "dash"].contains(URL(fileURLWithPath: shell).lastPathComponent) ? shell : "/bin/zsh"
    }
}
