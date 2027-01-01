import AppKit
import LiltCore

/// Everything the user has done to files from the shelf and the tray, from the ask to the result. A thin adapter around
/// `FileWorkLedger`, which holds every rule: this class runs the transforms, puts what they made on the shelf and what
/// they read on the clipboard, and does what their buttons say. With nothing to do it holds nothing and runs nothing.
@MainActor
final class FileWorkSource: ActivitySource, ActionHandling {
    typealias Run = (FileTransformKind, [URL], FileWorkControl) async -> FileTransformResult

    private struct Job {
        let control: FileWorkControl
        let urls: [URL]
        var whenDone: [(FileTransformResult) -> Void]
        var made: [MadeFile] = []
    }

    private var host: ActivityHost?
    private var ledger = FileWorkLedger()
    private var jobs: [Int: Job] = [:]
    /// Keeps macOS from slowing Lilt down or ending it while it works. The Mac can still go to sleep.
    private var assertion: NSObjectProtocol?
    private let run: Run
    private let pasteboard: NSPasteboard

    /// Puts files on the shelf; returns the ones it took.
    var keep: ([URL]) -> [URL] = { $0 }
    var takeOffShelf: ([String]) -> Void = { _ in }
    /// Where the shelf keeps what is nowhere else.
    var shelfFolder = ClipboardShelf.cacheDirectory
    /// Something new is on the clipboard.
    var onCopy: () -> Void = {}
    /// A file is on the shelf and nothing on the island says so.
    var onQuietResult: () -> Void = {}
    /// The island is about to lose this one's page, because of something the user did on it.
    var onEnd: (ActivityID) -> Void = { _ in }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var show: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    var trash = ClipboardShelf.putInTrash

    init(pasteboard: NSPasteboard = .general, run: @escaping Run = { await FileTransformer.run($0, on: $1, control: $2) }) {
        self.pasteboard = pasteboard
        self.run = run
    }

    func start(_ host: ActivityHost) { self.host = host }

    /// Lilt quits. What is not finished leaves nothing behind.
    func stop() {
        jobs.values.forEach { $0.control.stop() }
        jobs = [:]
        updateAssertion()
        StagingFolders.shared.removeAll()
    }

    /// Starts a transform, or finds the one that already does this. `whenDone` gets the result either way, and
    /// `.nothing([])` when it is stopped.
    @discardableResult
    func begin(_ kind: FileTransformKind, _ urls: [URL], whenDone: ((FileTransformResult) -> Void)? = nil) -> FileWork? {
        let files = urls.map(\.path), whenDone = whenDone.map { [$0] } ?? []
        if let running = ledger.running(kind, files) {
            jobs[running.number]?.whenDone += whenDone
            return running
        }
        guard !files.isEmpty else { return nil }
        let number = ledger.nextNumber
        let control = FileWorkControl { [weak self] share in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.send(.progressed(number, share)) } }
        }
        jobs[number] = Job(control: control, urls: urls, whenDone: whenDone)
        send(.start(kind, files: files))
        return ledger.work(number)
    }

    /// Its page came on screen, or left it.
    func viewed(_ id: ActivityID, _ isViewed: Bool) {
        if let number = FileWork.number(of: id) { send(.viewed(number, isViewed)) }
    }

    // MARK: - ActionHandling

    func perform(_ action: String, on id: ActivityID) {
        guard let number = FileWork.number(of: id), let work = ledger.work(number), let action = FileWork.Action(rawValue: action) else { return }
        switch action {
        case .stop: send(.dismiss(number))
        case .copy: copy(work)
        case .show: show(work.made.map { URL(fileURLWithPath: $0) })
        case .undo: undo(number)
        case .openLink:
            guard case .link(let url, _) = work.reading?.code?.content else { return }
            open(url)
            send(.dismiss(number))
        }
    }

    func dismiss(_ id: ActivityID) {
        if let number = FileWork.number(of: id) { send(.dismiss(number)) }
    }

    private func copy(_ work: FileWork) {
        if let reading = work.reading {
            guard let code = reading.code else { return }
            switch code.content {
            case .wifi(_, let password?): put(password, isSecret: true)
            case .signIn, .wifi: put(code.payload, isSecret: true)
            case .link, .words: put(code.payload)
            }
            send(.copied(work.number))
        } else if let path = work.made.first {
            // A cutout itself too, for apps that take no files.
            Task {
                let url = URL(fileURLWithPath: path), isPicture = work.kind == .removeBackground
                let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                    guard isPicture else { return nil }
                    return try? Data(contentsOf: url, options: .mappedIfSafe)
                }.value
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                if let data { item.setData(data, forType: .png) }
                pasteboard.clearContents()
                pasteboard.writeObjects([item])
                onCopy()
                send(.copied(work.number))
            }
        }
    }

    /// A secret is marked as password managers mark theirs, so that no clipboard history keeps it, Lilt's own included.
    private func put(_ text: String, isSecret: Bool = false) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // In one piece with the text, as another app may look at any moment.
        if isSecret { item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        onCopy()
    }

    /// Takes away what was made, unless someone has worked on it since.
    private func undo(_ number: Int) {
        guard let files = jobs[number]?.made, !files.isEmpty else { return }
        jobs[number]?.made = []
        Task { [trash] in
            let changed = await Task.detached(priority: .userInitiated) { () -> [URL] in
                files.compactMap { file -> URL? in
                    // One that is gone needs no undoing.
                    guard let now = MadeFile(file.url) else { return nil }
                    guard now.isUntouched(in: file) else { return file.url }
                    if trash(file.url) { return nil }
                    // No Trash here. A file is what Lilt itself made a moment ago. A whole folder is too much to
                    // take away for good.
                    guard now.isFile, (try? FileManager.default.removeItem(at: file.url)) != nil else { return file.url }
                    return nil
                }
            }.value
            takeOffShelf(files.map(\.url.path).filter { path in !changed.contains { $0.path == path } })
            send(changed.isEmpty ? .dismiss(number) : .keptChanged(number))
        }
    }

    // MARK: - Work

    private func send(_ event: FileWorkEvent) {
        for effect in ledger.reduce(event, now: Date()) { perform(effect) }
    }

    private func perform(_ effect: FileWorkEffect) {
        switch effect {
        case .run(let work): start(work)
        case .stop(let number):
            let job = jobs.removeValue(forKey: number)
            job?.control.stop()
            job?.whenDone.forEach { $0(.nothing([])) }
            updateAssertion()
        case .publish(let activity, let alert):
            if case .files(let work) = activity.content { FilePictures.shared.want(work) }
            host?.upsert(activity, alert: alert)
        case .end(let id):
            onEnd(id)
            host?.end(id)
            FilePictures.shared.forget(id)
            if let number = FileWork.number(of: id) { jobs[number] = nil }
        case .tellIfLong(let number, let delay): after(delay, .tookLong(number))
        case .tellIfStill(let number, let share, let delay): after(delay, .stoodStill(number, at: share))
        case .expire(let number, let deadline, let delay): after(delay, .expired(number, deadline: deadline))
        }
    }

    /// A length of time on screen, so it pauses while the Mac sleeps.
    private func after(_ delay: TimeInterval, _ event: FileWorkEvent) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.send(event) }
        }
    }

    private func start(_ work: FileWork) {
        guard let job = jobs[work.number] else { return }
        updateAssertion()
        Task { [weak self, run] in
            let result = await run(work.kind, job.urls, job.control)
            await self?.finish(work, result)
        }
    }

    private func finish(_ work: FileWork, _ result: FileTransformResult) async {
        let number = work.number, isWanted = jobs[number] != nil, originals = jobs[number]?.urls ?? []
        // Off the main thread, as the disk may take its time.
        let (made, saving) = await Task.detached(priority: .userInitiated) { () -> ([MadeFile], FileSaving?) in
            guard case .made(let urls, _) = result else { return ([], nil) }
            guard isWanted else {
                urls.forEach { try? FileManager.default.removeItem(at: $0) }
                return ([], nil)
            }
            let made = urls.compactMap(MadeFile.init)
            guard work.kind.shrinks, made.count == originals.count else { return (made, nil) }
            func total(_ files: [MadeFile]) -> Int64 { files.reduce(0) { $0 + $1.size } }
            return (made, FileSaving(before: total(originals.compactMap(MadeFile.init)), after: total(made)))
        }.value
        if work.kind.hasPage, let first = made.first { await FilePictures.shared.load(first.url, for: work) }
        guard let job = jobs[number] else {
            // Stopped in just this moment.
            if isWanted { made.forEach { try? FileManager.default.removeItem(at: $0.url) } }
            return
        }
        jobs[number]?.made = made
        jobs[number]?.whenDone = []

        var outcome = result
        switch result {
        case .made(let urls, let summary):
            let kept = keep(urls), missed = urls.filter { !kept.contains($0) }
            // What found no place beside its original is only on the shelf. Without one there, nothing would ever take it away.
            let lost = missed.filter { $0.deletingLastPathComponent().path == shelfFolder.path }
            lost.forEach { try? FileManager.default.removeItem(at: $0) }
            let left = urls.filter { !lost.contains($0) }
            let words = lost.isEmpty ? summary : FileTransformPlan.summary(summary, leaving: lost.map { _ in .failed })
            outcome = left.isEmpty ? .nothing([.failed]) : .made(left, summary: words)
            send(.finished(number, left.isEmpty ? .nothing([.failed]) : .made(left.map(\.path), summary: words), saving: lost.isEmpty ? saving : nil))
            if ledger.work(number) == nil, missed.isEmpty { onQuietResult() }
        case .read(let reading):
            if let copied = reading.copied { put(copied) }
            send(.finished(number, .read(reading)))
        case .nothing(let refusals): send(.finished(number, .nothing(refusals)))
        }
        if ledger.work(number) == nil { jobs[number] = nil }
        updateAssertion()
        job.whenDone.forEach { $0(outcome) }
    }

    private func updateAssertion() {
        let isWorking = !ledger.running.isEmpty && !jobs.isEmpty
        if isWorking, assertion == nil {
            assertion = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Working on files")
        } else if !isWorking, let assertion {
            ProcessInfo.processInfo.endActivity(assertion)
            self.assertion = nil
        }
    }
}
