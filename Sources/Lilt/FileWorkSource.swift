import AppKit
import LiltCore

/// Everything the user has done to files from the shelf and the tray, from the ask to the result. A thin adapter around
/// `FileWorkLedger`, which holds every rule: this class runs the transforms, puts what they made on the shelf and what
/// they read on the clipboard, and does what their buttons say. With nothing to do it holds nothing and runs nothing.
@MainActor
final class FileWorkSource: ActivitySource, ActionHandling {
    typealias Run = (FileWork, [URL], FileWorkControl) async -> FileTransformResult

    private struct Job {
        /// Of what runs now. Nil before that and once it is over.
        var control: FileWorkControl?
        let urls: [URL]
        var whenDone: [(FileTransformResult) -> Void]
        var made: [MadeFile] = []
        /// What was put on the clipboard. A clipboard history may still hold it after something else was copied.
        var copied: Set<String> = []
        var clipboardAtStart: Int?
        /// The video the slider describes, as it was before the first encode.
        var original: MadeFile?
    }

    private var host: ActivityHost?
    private var ledger = FileWorkLedger()
    private var jobs: [Int: Job] = [:]
    /// Keeps macOS from slowing Lilt down or ending it while it works. The Mac can still go to sleep.
    private var assertion: NSObjectProtocol?
    private let run: Run
    private let pasteboard: NSPasteboard
    private var latestRead: Int?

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
    /// Waits for a length of time on screen, so it pauses while the Mac sleeps. Tests replace it.
    var after: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }

    init(pasteboard: NSPasteboard = .general, run: @escaping Run = { await FileTransformer.run($0.kind, on: $1, limit: $0.limit, control: $2) }) {
        self.pasteboard = pasteboard
        self.run = run
    }

    func start(_ host: ActivityHost) { self.host = host }

    /// Lilt quits. What is not finished leaves nothing behind.
    func stop() {
        jobs.values.forEach { $0.control?.stop() }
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
            if kind == .copyText { expectText(running.number) }
            return running
        }
        guard !files.isEmpty else { return nil }
        let number = ledger.nextNumber
        jobs[number] = Job(urls: urls, whenDone: whenDone)
        if kind == .copyText { expectText(number) }
        send(.start(kind, files: files))
        return ledger.work(number)
    }

    /// Its words go on the clipboard when they are there, unless something else is asked for or copied meanwhile.
    private func expectText(_ number: Int) {
        latestRead = number
        jobs[number]?.clipboardAtStart = pasteboard.changeCount
    }

    /// Its page came on screen, or left it.
    func viewed(_ id: ActivityID, _ isViewed: Bool) {
        if let number = FileWork.number(of: id) { send(.viewed(number, isViewed)) }
    }

    /// Makes a finished video once more, in so many bytes.
    func resize(_ id: ActivityID, to bytes: Int64) {
        // Not while Undo is taking the copy away.
        if let number = FileWork.number(of: id), jobs[number]?.made.isEmpty == false { send(.resize(number, bytes)) }
    }

    // MARK: - ActionHandling

    func perform(_ action: String, on id: ActivityID) {
        guard let number = FileWork.number(of: id), let work = ledger.work(number), let action = FileWork.Action(rawValue: action) else { return }
        // The work ended just as Stop was to be pressed, and Open stands there now. Stop itself is never late.
        guard action == .stop || host?.canAnswer(id) != false else { return }
        switch action {
        case .stop: send(.dismiss(number))
        case .copy: copy(work)
        case .copyText:
            guard let reading = work.reading, let text = reading.clipboardText else { return }
            put(text, isSecret: reading.concealsText)
            send(.copiedText(number))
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
            let url = URL(fileURLWithPath: path, isDirectory: false)
            guard work.kind == .removeBackground else {
                put(url, picture: nil, for: work)
                return
            }
            Task {
                let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
                put(url, picture: data, for: work)
            }
        }
    }

    /// A cutout includes the picture itself for apps that take no files.
    private func put(_ url: URL, picture: Data?, for work: FileWork) {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if let picture { item.setData(picture, forType: .png) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        jobs[work.number]?.copied.insert(url.path)
        onCopy()
        send(.copied(work.number))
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
        Task { send(await takeAway(files) ? .dismiss(number) : .keptChanged(number)) }
    }

    /// Whether all of them went.
    private func takeAway(_ files: [MadeFile]) async -> Bool {
        let changed = await discard(files)
        takeOffShelf(files.map(\.url.path).filter { path in !changed.contains { $0.path == path } })
        return changed.isEmpty
    }

    /// A slow disk cannot hold up the island while it returns files to the Trash.
    private func discard(_ files: [MadeFile]) async -> [URL] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [trash] in
                continuation.resume(returning: files.filter { !$0.takeAway(using: trash) }.map(\.url))
            }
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
            let job = jobs[number]
            jobs[number]?.control = nil
            // One that was only made in another size goes back to the result it had.
            if ledger.work(number) == nil { jobs[number] = nil }
            job?.control?.stop()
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
        case .tellIfLong(let number, let delay): send(.tookLong(number), after: delay)
        case .tellIfStill(let number, let share, let delay): send(.stoodStill(number, at: share), after: delay)
        case .expire(let number, let deadline, let delay): send(.expired(number, deadline: deadline), after: delay)
        }
    }

    private func send(_ event: FileWorkEvent, after delay: TimeInterval) { after(delay) { [weak self] in self?.send(event) } }

    private func start(_ work: FileWork) {
        let number = work.number
        guard let job = jobs[number] else { return }
        let control = FileWorkControl { [weak self] share in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.send(.progressed(number, share)) } }
        }
        jobs[number]?.control = control
        updateAssertion()
        Task { [weak self, run] in
            var original: MadeFile?
            if work.kind.shrinks, job.urls.count == 1 {
                let url = job.urls[0]
                original = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: MadeFile(url)) }
                }
                guard !control.isStopped else { return }
                if work.limit != nil, original == nil || original != job.original {
                    self?.originalChanged(number, control)
                    return
                }
            }
            let result = await run(work, job.urls, control)
            await self?.finish(work, job.urls, original, control, result)
        }
    }

    private func originalChanged(_ number: Int, _ control: FileWorkControl) {
        guard jobs[number]?.control === control else { return }
        jobs[number]?.control = nil
        send(.finished(number, .originalChanged))
        updateAssertion()
    }

    private func finish(_ work: FileWork, _ originals: [URL], _ original: MadeFile?, _ control: FileWorkControl, _ result: FileTransformResult) async {
        let number = work.number
        let made: [MadeFile]
        if case .made(let files, _, _) = result { made = files } else { made = [] }
        var picture: NSImage?
        if !control.isStopped, work.kind.hasPage, let first = made.first { picture = await FilePictures.shared.read(first.url, for: work) }
        var saving: FileSaving?, sizes: SizeChoice?
        if !control.isStopped, work.kind.shrinks, made.count == originals.count {
            let details = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.look(at: made, of: work, originals, original))
                }
            }
            (saving, sizes) = (details.saving, details.sizes)
            if work.limit != nil, !details.unchanged {
                _ = await discard(made)
                originalChanged(number, control)
                return
            }
        }
        guard let job = jobs[number], job.control === control else {
            if !made.isEmpty { _ = await discard(made) }
            return
        }
        if sizes != nil { jobs[number]?.original = original }
        jobs[number]?.whenDone = []
        jobs[number]?.control = nil

        var outcome = result
        switch result {
        case .made(_, let summary, let refusals):
            let urls = made.map(\.url)
            let kept = keep(urls), missed = urls.filter { !kept.contains($0) }
            // What found no place beside its original is only on the shelf. Without one there, nothing would ever take it away.
            let lost = missed.filter { $0.deletingLastPathComponent().path == shelfFolder.path }
            let left = made.filter { !lost.contains($0.url) }
            let words = lost.isEmpty ? summary : FileTransformPlan.summary(summary, leaving: lost.map { _ in .failed })
            let skipped = refusals + lost.map { _ in FileTransformRefusal.failed }
            outcome = left.isEmpty ? .nothing(skipped) : .made(left, summary: words, leaving: skipped)
            if let picture, !left.isEmpty { FilePictures.shared.store(after: picture, for: work.activityID) }
            if !left.isEmpty { jobs[number]?.made = left }
            send(.finished(number, left.isEmpty ? .nothing(skipped) : .made(left.map(\.url.path), summary: words, leaving: skipped),
                           saving: lost.isEmpty ? saving : nil, sizes: sizes))
            if !left.isEmpty, !job.made.isEmpty {
                let onClipboard = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                let copied = job.copied.union(onClipboard.map(\.path))
                let old = job.made.filter { file in
                    !copied.contains(file.url.path) && !ledger.running.contains { $0.files.contains(file.url.path) }
                }
                if !old.isEmpty { Task { _ = await takeAway(old) } }
            }
            if !lost.isEmpty { _ = await discard(made.filter { lost.contains($0.url) }) }
            if ledger.work(number) == nil, missed.isEmpty { onQuietResult() }
        case .read(var reading):
            if latestRead != number || job.clipboardAtStart != pasteboard.changeCount { reading.waitForCopy() }
            if let copied = reading.copied { put(copied, isSecret: reading.concealsText) }
            outcome = .read(reading)
            send(.finished(number, .read(reading)))
        case .nothing(let refusals): send(.finished(number, .nothing(refusals)))
        }
        if ledger.work(number) == nil { jobs[number] = nil }
        updateAssertion()
        job.whenDone.forEach { $0(outcome) }
    }

    /// The slider belongs to the video that was encoded, even if another has taken its place.
    private nonisolated static func look(at made: [MadeFile], of work: FileWork, _ originals: [URL], _ original: MadeFile?)
        -> (saving: FileSaving?, sizes: SizeChoice?, unchanged: Bool) {
        let sizes = work.sizes == nil && original?.isFile == true ? MediaShrinker.facts(originals[0]).flatMap { SizeChoice($0.facts) } : nil
        let before = originals.compactMap(MadeFile.init)
        if originals.count == 1, original == nil || before.first != original { return (nil, nil, false) }
        func total(_ files: [MadeFile]) -> Int64 { files.reduce(0) { $0 + $1.size } }
        return (FileSaving(before: total(before), after: total(made)), sizes, true)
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
