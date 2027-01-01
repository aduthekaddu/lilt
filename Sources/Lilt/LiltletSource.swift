import AppKit
import LiltCore
import LiltletKit
import Observation

/// The Liltlets on this Mac, which of them the user switched on, and their programs. `LiltletLedger` has the rules of
/// one of them; this class starts and stops what it says and puts its card on the island. Settings reads the same object.
@MainActor @Observable
final class LiltletSource: ActivitySource, ActionHandling {
    /// What the page of one sends here.
    enum Ask {
        case press(LiltletTarget)
        case submit(String, String)
        case tryAgain, settings
    }

    /// In the order Settings lists them.
    private(set) var folders: [LiltletFolder] = []
    private(set) var choices: [String: LiltletChoice]
    /// What went wrong with those that are on, for Settings.
    private(set) var failures: [String: LiltletFailure] = [:]
    /// Why the last folder that was added is not here.
    private(set) var problem: String?

    @ObservationIgnored var store: ([String: LiltletChoice]) -> Void = { _ in }
    @ObservationIgnored var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var copy: (String) -> Void = { _ in }
    @ObservationIgnored var showSettings: () -> Void = {}

    let bundled: URL?
    let own: URL, files: URL
    private let home: URL
    @ObservationIgnored private var host: ActivityHost?
    @ObservationIgnored private var runs: [String: Run] = [:]
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var look: Task<Void, Never>?

    /// One that is switched on.
    private final class Run {
        enum Program {
            case none
            /// Being looked through and started. What it is to hear meanwhile waits.
            case starting([LiltletEvent], isToStop: Bool)
            case running(LiltletProcess)
        }

        let folder: LiltletFolder
        var ledger: LiltletLedger
        var program = Program.none
        var wake: DispatchWorkItem?
        /// Tells the ledger that its page came or went.
        var settle: DispatchWorkItem?

        init(_ folder: LiltletFolder, _ manifest: LiltletManifest) { (self.folder, ledger) = (folder, LiltletLedger(manifest)) }
    }

    /// How long a page has to be on screen before its program starts.
    private static let settles = 0.15

    init(choices: [String: LiltletChoice] = [:], bundled: URL? = Bundle.main.resourceURL?.appendingPathComponent("Liltlets", isDirectory: true),
         support: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let places = support.map { LiltletFolder.home(in: $0) } ?? LiltletFolder.home()
        (self.choices, self.bundled, own, files, self.home) = (choices, bundled, places.programs, places.files, home)
    }

    // MARK: - The part

    func start(_ host: ActivityHost) {
        self.host = host
        refresh()
    }

    func stop() {
        look?.cancel()
        for id in Array(runs.keys) { turnOff(id) }
        host = nil
    }

    /// Lilt quits. The programs cannot go on without it.
    func shutdown() {
        for run in runs.values { if case .running(let program) = run.program { program.kill() } }
    }

    /// Reads the folders again. Nothing watches them: this happens when Lilt starts, when Settings shows them and when `lilt plugin` says so.
    func refresh(_ whenDone: @escaping @MainActor () -> Void = {}) {
        look?.cancel()
        look = Task { [bundled, own] in
            let found = await Task.detached(priority: .userInitiated) { LiltletFolder.all(bundled: bundled, own: own) }.value
            guard !Task.isCancelled else { return }
            if folders != found { folders = found }
            follow()
            whenDone()
        }
    }

    // MARK: - What the user chose

    func standing(of folder: LiltletFolder) -> LiltletChoice.Standing { LiltletChoice.standing(of: folder, choices[folder.id]) }

    /// The user has seen what it may do and switched it on, or switched it off.
    func set(_ folder: LiltletFolder, on: Bool) {
        guard let consent = folder.consent else { return }
        choices[folder.id] = LiltletChoice(consent: consent, isOn: on)
        store(choices)
        follow()
    }

    /// Copies a folder that was dropped or chosen. It is there and off afterwards.
    func add(_ source: URL) {
        problem = nil
        Task { [own] in
            do {
                _ = try await Task.detached(priority: .userInitiated) { try LiltletFolder.add(source, to: own) }.value
                refresh()
            } catch {
                problem = "\(source.lastPathComponent) was not added. \(error)"
            }
        }
    }

    /// Puts its folder and what it kept in the Trash.
    func remove(_ folder: LiltletFolder) {
        guard folder.origin == .user else { return }
        turnOff(folder.id)
        choices[folder.id] = nil
        store(choices)
        try? FileManager.default.trashItem(at: folder.url, resultingItemURL: nil)
        if folder.manifest != nil { try? FileManager.default.trashItem(at: files.appendingPathComponent(folder.id), resultingItemURL: nil) }
        refresh()
    }

    /// Has a page for each that is on and as the user agreed to it, and for no other.
    private func follow() {
        guard let host else { return }
        for (id, run) in runs where !folders.contains(where: { $0 == run.folder && standing(of: $0) == .on }) { turnOff(id) }
        for (place, folder) in folders.enumerated() {
            guard runs[folder.id] == nil, standing(of: folder) == .on, var manifest = folder.manifest else { continue }
            if !KnownSymbols.has(manifest.symbol) { manifest.symbol = LiltletManifest.defaultSymbol }
            let run = Run(folder, manifest)
            runs[folder.id] = run
            // The oldest of all, so they come after everything that goes on, and in this order.
            host.upsert(Activity(id: LiltletPage.activityID(folder.id), source: LiltletPage.source, priority: .background, content: .liltlet(run.ledger.page),
                                 startedAt: .distantPast + Double(folders.count - place)))
            if seen.contains(folder.id) { show(run, true) }
        }
    }

    private func turnOff(_ id: String) {
        guard let run = runs[id] else { return }
        send(.stop, to: run)
        run.settle?.cancel()
        run.wake?.cancel()
        runs[id] = nil
        if failures[id] != nil { failures[id] = nil }
        host?.end(LiltletPage.activityID(id))
    }

    // MARK: - Running

    /// The pages that are on screen now.
    func lookAt(_ isSeen: (ActivityID) -> Bool) {
        for (id, run) in runs {
            let isSeen = isSeen(LiltletPage.activityID(id))
            guard isSeen != seen.contains(id) else { continue }
            if isSeen { seen.insert(id) } else { seen.remove(id) }
            show(run, isSeen)
        }
    }

    /// Later either way: this is called while the island changes. A page that only slides by starts nothing.
    private func show(_ run: Run, _ isSeen: Bool) {
        run.settle?.cancel()
        let settle = DispatchWorkItem { [weak self, weak run] in
            MainActor.assumeIsolated { if let run { self?.send(.shown(isSeen), to: run) } }
        }
        run.settle = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + (isSeen ? Self.settles : 0), execute: settle)
    }

    func ask(_ ask: Ask, of id: ActivityID) {
        guard let run = runs.first(where: { LiltletPage.activityID($0.key) == id })?.value else { return }
        switch ask {
        case .press(let target): send(.pressed(target), to: run)
        case .submit(let input, let text): send(.submitted(input, text: text), to: run)
        case .tryAgain: send(.tryAgain, to: run)
        case .settings: showSettings()
        }
    }

    /// A button pressed with the keyboard.
    func perform(_ action: String, on id: ActivityID) {
        guard case .liltlet(let page)? = host?.activity(id)?.content, let target = page.target(ofAction: action) else { return }
        ask(.press(target), of: id)
    }

    /// Its page goes only with its switch.
    func dismiss(_ id: ActivityID) {}

    private func send(_ event: LiltletLedger.Event, to run: Run) {
        let before = run.ledger.page
        let effects = run.ledger.reduce(event, now: Date())
        for effect in effects { perform(effect, for: run) }
        let page = run.ledger.page, id = page.manifest.id
        guard page != before, runs[id] === run, let host else { return }
        let failure: LiltletFailure? = if case .failed(let failure) = page.status { failure } else { nil }
        if failures[id] != failure { failures[id] = failure }
        host.upsert(Activity(id: LiltletPage.activityID(id), source: LiltletPage.source, priority: page.live == nil ? .background : .ambient, content: .liltlet(page),
                             startedAt: .distantPast), alert: false)
    }

    private func perform(_ effect: LiltletLedger.Effect, for run: Run) {
        switch effect {
        case .start(let first): start(run, first)
        case .tell(let event):
            switch run.program {
            case .none: break
            case .starting(let events, let isToStop): run.program = .starting(events + [event], isToStop: isToStop)
            case .running(let program): program.tell(event)
            }
        case .end:
            switch run.program {
            case .none: break
            case .starting(let events, _): run.program = .starting(events, isToStop: true)
            case .running(let program): program.stop()
            }
        case .wake(let date):
            run.wake?.cancel()
            run.wake = nil
            guard let date else { return }
            let wake = DispatchWorkItem { [weak self, weak run] in
                MainActor.assumeIsolated { if let run { self?.send(.woke, to: run) } }
            }
            run.wake = wake
            // A moment late rather than a moment early, when it would do nothing.
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow) + 0.01, execute: wake)
        case .open(let link): if let url = URL(string: link) { open(url) }
        case .copy(let text): copy(text)
        }
    }

    /// Looks through its files once more, so what starts is what the user agreed to, and starts it. Both off the main thread.
    private func start(_ run: Run, _ first: LiltletEvent) {
        run.program = .starting([], isToStop: false)
        let folder = run.folder, files = files.appendingPathComponent(folder.id, isDirectory: true), home = home
        let hours = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        let surroundings = (locale: Locale.current.identifier, zone: TimeZone.current.identifier, uses24Hours: !hours.contains("a"))
        let report: @Sendable (LiltletProcess.Report) -> Void = { [weak self, weak run] report in
            MainActor.assumeIsolated { if let self, let run { self.hear(report, from: run) } }
        }
        Task.detached(priority: .userInitiated) {
            let started: Result<LiltletProcess, LiltletFailure>
            let now = LiltletFolder(url: folder.url, origin: folder.origin, content: LiltletFolder.read(folder.url, folder.origin))
            if let manifest = now.manifest, now.consent == folder.consent {
                do throws(LiltletProblem) {
                    let fence = try LiltletFence(manifest, code: folder.url, data: files, home: home)
                    let environment = fence.environment(locale: surroundings.locale, timeZone: surroundings.zone, uses24Hours: surroundings.uses24Hours)
                    started = .success(try LiltletProcess(fence, environment: environment, first: first, report: report))
                } catch { started = .failure(.notStarted(error.reason)) }
            } else {
                started = .failure(.changed)
            }
            await self.started(started, for: run)
        }
    }

    private func started(_ result: Result<LiltletProcess, LiltletFailure>, for run: Run) {
        guard case .starting(let events, let isToStop) = run.program else { return }
        switch result {
        case .success(let program):
            run.program = .running(program)
            events.forEach { program.tell($0) }
            if isToStop { program.stop() }
        case .failure(let failure):
            run.program = .none
            if !isToStop { send(.broke(failure), to: run) }
            send(.ended(.exited(0), lastWords: nil), to: run)
        }
    }

    private func hear(_ report: LiltletProcess.Report, from run: Run) {
        switch report {
        case .said(.card(let card)): send(.said(.card(card.withKnownSymbols)), to: run)
        case .said(let message): send(.said(message), to: run)
        case .passedOver: break
        case .broke(let failure): send(.broke(failure), to: run)
        case .ended(let end, let words):
            run.program = .none
            send(.ended(end, lastWords: words), to: run)
        }
    }
}

extension LiltletCard {
    /// Without the symbols that this macOS does not have, which would leave holes.
    @MainActor var withKnownSymbols: LiltletCard {
        func known(_ symbol: String?) -> String? { symbol.flatMap { KnownSymbols.has($0) ? $0 : nil } }
        func known(_ button: LiltletButton) -> LiltletButton {
            var button = button
            button.symbol = known(button.symbol)
            return button
        }
        var card = self
        card.symbol = known(symbol)
        card.live?.symbol = known(live?.symbol)
        card.body = body.map { block in
            switch block.kind {
            case .rows(let rows):
                LiltletBlock(.rows(rows.map { row in
                    var row = row
                    row.symbol = known(row.symbol)
                    if let action = row.action { row.action = known(action) }
                    return row
                }), isHalf: block.isHalf)
            case .buttons(let buttons): LiltletBlock(.buttons(buttons.map { known($0) }), isHalf: block.isHalf)
            case .gauges, .chart, .input, .text: block
            }
        }
        return card
    }
}

/// Which SF Symbols this macOS has. A card that comes every second asks for the same few.
@MainActor
enum KnownSymbols {
    private static var known: [String: Bool] = [:]

    static func has(_ symbol: String) -> Bool {
        if let answer = known[symbol] { return answer }
        // A program can make up names without end.
        if known.count > 500 { known = [:] }
        let answer = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
        known[symbol] = answer
        return answer
    }
}
