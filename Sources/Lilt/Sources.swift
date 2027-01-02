import AppKit
import LiltCore

/// Something that feeds activities or HUDs into the island.
@MainActor
protocol ActivitySource: AnyObject {
    func start(_ host: ActivityHost)
    func stop()
}

/// A source whose activities offer actions. The app hands it presses on its own activities
/// only, after checking that the activity still offers the action (`ActivityActionRouting`).
@MainActor
protocol ActionHandling: AnyObject {
    func perform(_ action: String, on id: ActivityID)
    /// The user closed the activity from the open island.
    func dismiss(_ id: ActivityID)
}

/// The narrow surface a source may use. Sources never touch the model directly.
@MainActor
final class ActivityHost {
    private let controller: IslandController
    var uptime: () -> TimeInterval {
        get { controller.uptime }
        set { controller.uptime = newValue }
    }

    init(controller: IslandController) {
        self.controller = controller
    }

    func upsert(_ activity: Activity, alert: Bool = false) {
        controller.send(.upsert(activity, alert: alert))
    }

    func end(_ id: ActivityID) {
        controller.send(.end(id))
    }

    func hud(_ state: HUDState) {
        controller.send(.hud(state))
    }

    func suppress(_ reason: Suppression, _ on: Bool) {
        controller.send(.suppress(reason, on))
    }

    func activity(_ id: ActivityID) -> Activity? {
        controller.model.activities[id]
    }

    /// Whether its buttons are on screen, in its peek or on its page.
    func showsButtons(of id: ActivityID) -> Bool {
        controller.model.peek == id || controller.model.expansion.page == .activity(id)
    }

    /// A second click must not answer a new question. Each piece and the island keep their own half second.
    func canAnswer(_ id: ActivityID) -> Bool {
        let since = controller.model.activities.loose.contains(id) ? controller.pieceOfferedSince(id) : controller.offeredSince
        guard let since else { return false }
        return uptime() - since >= 0.5
    }

    /// Tells one source, after every event, what the island holds. Nil ends it.
    func follow(_ onChange: ((IslandModel) -> Void)?) { controller.onFollow = onChange }
}

/// Countdown timers started from the island or the CLI, kept across launches. A thin adapter
/// around `TimerLedger`, which holds every rule: this class saves to UserDefaults, shows the
/// timers, plays the chime, and tells the ledger when to look at the clock. The only scheduled
/// work is a single wake-up at the moment the next timer finishes.
@MainActor
final class TimerSource: ActivitySource {
    private var host: ActivityHost?
    private var ledger = TimerLedger()
    private var wakeUp: DispatchSourceTimer?
    private var clockObserver: NSObjectProtocol?
    private let defaults: UserDefaults
    private static let key = "timers"
    /// Plays a chime when a timer finishes (a setting).
    var playsSound = true
    /// Fires when a Focus Studio focus block finishes so Pip can celebrate.
    var onFocusCompleted: (() -> Void)?
    /// Fires when a Focus block starts or stops running (`TimerLedger.isFocusing`), for the focus soundscape.
    var onFocusing: ((Bool) -> Void)?
    private var isFocusing = false
    /// Counts the starts, so that the deadline of an earlier one's Undo does not end the Undo of this one.
    private var run = 0
    /// Does something after a length of time on screen, which pauses while the Mac sleeps.
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start(_ host: ActivityHost) {
        self.host = host
        run += 1
        clockObserver = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.checkClock) }
        }
        send(.launch(saved: (defaults.array(forKey: Self.key) ?? []).compactMap(SavedTimer.init(propertyList:))))
    }

    /// Takes the timers off the island. They stay saved, so the next start brings them back.
    func stop() {
        if let clockObserver { NotificationCenter.default.removeObserver(clockObserver) }
        clockObserver = nil
        wake(at: nil)
        for id in ledger.ids { host?.end(id) }
        ledger = TimerLedger()
        host = nil
        noteFocusing()
    }

    var hasRoom: Bool { ledger.nextID != nil }

    /// Nil when there are already `TimerLedger.maximumTimers`.
    @discardableResult
    func startTimer(duration: TimeInterval, label: String) -> ActivityID? {
        guard host != nil, let id = ledger.nextID else { return nil }
        send(.start(duration: duration, label: label))
        return id
    }

    /// Starts a Focus Studio Pomodoro timer (default 25m Focus block).
    @discardableResult
    func startFocus(_ session: FocusSession = FocusSession()) -> ActivityID? {
        guard host != nil, let id = ledger.nextID else { return nil }
        send(.startFocus(session))
        return id
    }

    /// Advances a finished or active Focus Studio timer to the next Pomodoro phase.
    @discardableResult
    func advanceFocus(_ id: ActivityID) -> ActivityID? {
        let nextID = ledger.nextID
        send(.advanceFocus(id))
        return nextID.flatMap { ledger.ids.contains($0) ? $0 : nil }
    }

    func toggle(_ id: ActivityID) {
        send(.toggle(id))
    }

    func extend(_ id: ActivityID, by seconds: TimeInterval) {
        send(.extend(id, by: seconds))
    }

    func rename(_ id: ActivityID, to name: String) {
        send(.rename(id, name))
    }

    /// Stops a timer, or takes a finished one off the island. False when there is no such timer,
    /// or it was stopped before.
    @discardableResult
    func cancel(_ id: ActivityID) -> Bool {
        guard case .timer(let timer) = host?.activity(id)?.content, !timer.isStopped else { return false }
        send(.cancel(id))
        return true
    }

    /// Brings back the timer cancelled a moment ago.
    func undo() {
        send(.undo)
    }

    /// Whether `id` is a timer, also one that finished or was stopped a moment ago.
    func owns(_ id: ActivityID) -> Bool { ledger.ids.contains(id) }

    private func send(_ event: TimerEvent) {
        // While Timers is off the saved ones stay as they are.
        guard host != nil else { return }
        for effect in ledger.reduce(event, now: Date()) { perform(effect) }
        noteFocusing()
    }

    private func noteFocusing() {
        guard ledger.isFocusing != isFocusing else { return }
        isFocusing = ledger.isFocusing
        onFocusing?(isFocusing)
    }

    private func perform(_ effect: TimerEffect) {
        switch effect {
        case .publish(let activity, let alert):
            host?.upsert(activity, alert: alert)
            if alert, case .timer(let content) = activity.content, content.isFinished, content.focus?.kind == .focus {
                onFocusCompleted?()
            }
        case .end(let id):
            host?.end(id)
        case .chime:
            if playsSound {
                if SoundEngine.shared.enabled {
                    SoundEngine.shared.play(.timerDone)
                } else {
                    NSSound(named: "Glass")?.play()
                }
            }
        case .expireUndo(let number, let delay):
            after(delay) { [weak self, run] in
                guard let self, self.run == run else { return }
                self.send(.undoExpired(number: number))
            }
        case .wake(let date):
            wake(at: date)
        case .save(let timers):
            defaults.set(timers.map(\.propertyList), forKey: Self.key)
        }
    }

    /// A strict timer rather than `asyncAfter`, which the system may run late by a tenth of the
    /// delay (up to a minute), and which App Nap may delay further. On the wall clock, so a timer
    /// that ends during sleep finishes at wake.
    private func wake(at date: Date?) {
        wakeUp?.cancel()
        wakeUp = nil
        guard let date else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.send(.checkClock) }
        }
        timer.resume()
        wakeUp = timer
    }
}

/// Live activities from other processes, delivered as distributed notifications carrying a
/// JSON `ExternalActivityRequest`. Every request is validated and rate-limited here.
@MainActor
final class ExternalActivityReceiver: NSObject, ActivitySource {
    private var host: ActivityHost?
    /// When each activity was last updated, in system uptime.
    private var lastAccepted: [ActivityID: TimeInterval] = [:]
    private var live: Set<ActivityID> = []
    /// The commands of `lilt run` that are still going, and when each was announced.
    private var commands: [ActivityID: (watch: ProcessWatch, since: ContinuousClock.Instant)] = [:]
    private var budget = TokenBucket(capacity: 40, refillPerSecond: 20)
    static let maximumLive = 16

    func start(_ host: ActivityHost) {
        self.host = host
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)),
            name: Notification.Name(ExternalActivityRequest.notificationName), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        for id in live { host?.end(id) }
        live = []
        commands = [:]
    }

    @objc private func received(_ notification: Notification) {
        guard notification.isForThisProcess else { return }
        guard let payload = notification.userInfo?[ExternalActivityRequest.payloadKey] as? String else {
            notification.answer(.refused(reason: "the request names no activity"))
            return
        }
        notification.answer(handle(payload))
    }

    /// `now` dates the activity. The limits run on `uptime`, which setting the clock does not move.
    func handle(_ payload: String, now: Date = Date(),
                uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CommandReply.Outcome {
        // A global budget before any parsing: a flood from one process costs a few comparisons.
        guard budget.take(at: uptime) else {
            return .refused(reason: "too many requests at once; Lilt takes about \(Int(budget.refillPerSecond)) a second")
        }
        do {
            let request = try ExternalActivityRequest.decode(payload)
            let id = try request.activityID()
            live = live.filter { host?.activity($0) != nil }
            commands = commands.filter { host?.activity($0.key) != nil }
            lastAccepted = lastAccepted.filter { uptime - $0.value < 1 }
            let isShown = host?.activity(id) != nil
            var warning: String?
            if !isShown, request.action == .end || request.isUpdate == true {
                warning = "there was no activity '\(request.id)'" + (request.client.map { " from client '\($0)'" } ?? "")
                    + (request.action == .end ? "" : "; started it")
            }
            switch request.action {
            case .end:
                host?.end(id)
                live.remove(id)
                commands[id] = nil
            case .upsert, .run:
                if let last = lastAccepted[id], uptime - last < ExternalActivityRequest.minimumUpdateInterval {
                    return .refused(reason: "activity '\(request.id)' was updated less than \(ExternalActivityRequest.minimumUpdateInterval) s ago")
                }
                guard live.contains(id) || live.count < Self.maximumLive else {
                    return .refused(reason: "Lilt already shows \(Self.maximumLive) activities from scripts; end one first")
                }
                var activity = try request.activity(now: now)
                if let missing = activity.replaceMissingSymbol(with: ExternalActivityRequest.defaultSymbol) {
                    warning = (warning.map { $0 + ". " } ?? "") + missing
                }
                commands[id] = nil
                if request.action == .run {
                    guard let watch = ProcessWatch(request.process ?? 0, onEnd: { [weak self] end in
                        MainActor.assumeIsolated { self?.commandEnded(id, end) }
                    }) else { return .refused(reason: "the command is not running") }
                    commands[id] = (watch, .now)
                }
                lastAccepted[id] = uptime
                live.insert(id)
                // A command that starts is no news to whoever started it. Its result is.
                host?.upsert(activity, alert: request.action == .run ? false : request.alert ?? !isShown)
            }
            return .accepted(warning: warning)
        } catch {
            return .refused(reason: String(describing: error))
        }
    }

    /// Shows how the command of `lilt run` ended, unless the user has closed its activity.
    private func commandEnded(_ id: ActivityID, _ end: ProcessEnd) {
        guard let command = commands.removeValue(forKey: id), let running = host?.activity(id) else { return }
        let duration = (ContinuousClock.now - command.since) / .seconds(1)
        host?.upsert(CommandRun.result(of: running, end: end, after: duration, now: Date()), alert: true)
    }
}

extension Activity {
    /// Shows `symbol` when macOS does not have the one a script named, and returns the words that
    /// tell the script so.
    mutating func replaceMissingSymbol(with symbol: String) -> String? {
        guard case .generic(var generic) = content,
              NSImage(systemSymbolName: generic.symbol, accessibilityDescription: nil) == nil else { return nil }
        defer {
            generic.symbol = symbol
            content = .generic(generic)
        }
        return "macOS has no symbol '\(generic.symbol)'; the activity shows '\(symbol)'"
    }
}

/// Allows short bursts but bounds the sustained rate. Times are system uptime, which only goes forward.
struct TokenBucket {
    let capacity: Double
    let refillPerSecond: Double
    private var tokens: Double
    private var last: TimeInterval?

    init(capacity: Double, refillPerSecond: Double) {
        self.capacity = capacity
        self.refillPerSecond = refillPerSecond
        tokens = capacity
    }

    mutating func take(at time: TimeInterval) -> Bool {
        if let last { tokens = min(capacity, tokens + (time - last) * refillPerSecond) }
        last = time
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

/// Files dropped on the island, kept across launches. A thin adapter around `ShelfLedger`,
/// which holds every rule: this class saves to UserDefaults, runs the per-path file checks the
/// ledger asks for off the main thread, times them out, and publishes the shelf. A drop does no file
/// system work on the main thread (the drag source vouches for its files); checks run on launch,
/// after a drop and every few seconds while the shelf is open.
@MainActor
final class ShelfSource: ActivitySource {
    private var host: ActivityHost?
    private var ledger = ShelfLedger()
    var shelf: ShelfContent { ledger.shelf }
    private let defaults: UserDefaults
    /// The shelf's paths, oldest first: all that Lilt 1.0.0 reads and writes.
    private static let pathsKey = "shelfPaths"
    /// What else is known about those files (`ShelfRecord`), as a property list.
    private static let recordsKey = "shelfRecords"
    private var stopped = true
    /// An earlier undo deadline must not end a new offer after a restart.
    private var run = 0
    private var watchdogs: [Int: Task<Void, Never>] = [:]

    private let captures: URL?
    private var launchCaptures: Set<String> = []

    init(defaults: UserDefaults = .standard, captures: URL? = nil) {
        self.captures = captures
        self.defaults = defaults
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        run += 1
        for check in ledger.pendingTimeouts {
            watch(check.path, generation: check.generation, after: max(0, check.deadline.timeIntervalSinceNow))
        }
        if let captures {
            let files = try? FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)
            launchCaptures = Set((files ?? []).map(\.path))
        }
        let records = defaults.data(forKey: Self.recordsKey).flatMap { try? PropertyListDecoder().decode([ShelfRecord].self, from: $0) }
        send(.launch(saved: ShelfRecord.saved(paths: defaults.stringArray(forKey: Self.pathsKey) ?? [], records: records ?? [])))
    }

    /// Takes the shelf off the island. Its files stay saved, so the next start brings them back.
    func stop() {
        stopped = true
        for watchdog in watchdogs.values { watchdog.cancel() }
        watchdogs = [:]
        host?.end(IslandModel.shelfID)
        ledger.stop()
    }

    /// Keeps dropped files and returns the ones it kept. Not all of them when there is no room: what was pasted
    /// here is in no other place, so it does not leave to make some. Only the last few hundred files of a drop
    /// are looked at.
    @discardableResult
    func add(_ urls: [URL]) -> [URL] {
        let items = urls.suffix(4 * ShelfContent.maximumItems).filter(\.isFileURL).map {
            ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath)
        }
        guard !stopped, !items.isEmpty else { return [] }
        send(.drop(items, keeping: pasted))
        // Each new file gets its bookmark now, so it can be followed even if it is renamed before
        // the shelf is opened.
        let shelved = Set(shelf.items.map(\.path))
        revalidate()
        return urls.filter { $0.isFileURL && shelved.contains($0.path) }
    }

    func remove(_ paths: [String]) {
        send(.remove(paths: Set(paths)))
    }

    func clear() {
        send(.clear)
    }

    /// What was pasted here, and is nowhere else.
    private var pasted: Set<String> {
        ledger.retainedPaths.filter { ($0 as NSString).deletingLastPathComponent == captures?.path }
    }

    /// Puts back what was just removed, and checks where those files are now.
    func undo() {
        send(.undo(keeping: pasted))
        revalidate()
    }

    /// Follows files that were renamed or moved since they were shelved, and marks those that
    /// cannot be found.
    func revalidate() {
        send(.revalidate)
    }

    private func send(_ event: ShelfEvent) {
        // Its page can still be fading out, with buttons that would clear what is saved.
        if stopped {
            // A completed check frees its place even while the shelf is off.
            if case .checkReturned = event { _ = ledger.reduce(event, now: Date()) }
            return
        }
        let before = ledger.retainedPaths
        let effects = ledger.reduce(event, now: Date())
        if let captures {
            var candidates = before.subtracting(ledger.retainedPaths)
            // A bookmark can find a renamed capture during restore.
            if !ledger.isRestoring && ledger.unreachable.isEmpty {
                candidates.formUnion(launchCaptures)
                launchCaptures.removeAll()
            }
            if !candidates.isEmpty {
                ClipboardShelf.discard(candidates, in: captures, keeping: ledger.retainedPaths)
            }
        }
        for effect in effects { perform(effect) }
    }

    private func perform(_ effect: ShelfEffect) {
        switch effect {
        case .save(let records):
            defaults.set(records.map(\.path), forKey: Self.pathsKey)
            defaults.set(try? PropertyListEncoder().encode(records), forKey: Self.recordsKey)
        case .publish(let content):
            guard !stopped else { return }
            host?.upsert(Activity(id: IslandModel.shelfID, source: "shelf", priority: .background,
                                  content: .shelf(content), startedAt: Date()), alert: false)
        case .end:
            guard !stopped else { return }
            host?.end(IslandModel.shelfID)
        case .expireUndo(let number, let delay):
            // A length of time on screen, so it pauses while the Mac sleeps.
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, run] in
                MainActor.assumeIsolated {
                    guard let self, self.run == run, !self.stopped else { return }
                    self.send(.undoExpired(number: number))
                }
            }
        case .check(let path, let bookmark, let generation):
            // A hung file system call (a dead network volume) never returns; the watchdog lets
            // the ledger mark the path unreachable without waiting for it.
            watch(path, generation: generation, after: ShelfLedger.checkTimeout)
            Task { [weak self] in
                let found = await ShelfFinder.find(path, bookmark: bookmark)
                guard let self else { return }
                self.watchdogs.removeValue(forKey: generation)?.cancel()
                self.send(.checkReturned(path: path, generation: generation, found: found))
            }
        case .ignored:
            break
        }
    }

    private func watch(_ path: String, generation: Int, after delay: TimeInterval) {
        watchdogs[generation] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.watchdogs[generation] = nil
            self.send(.checkTimedOut(path: path, generation: generation))
        }
    }
}

/// Finds a shelved file on disk.
private enum ShelfFinder {
    /// The file at `path`, or the one `bookmark` leads to when nothing is there. Runs on a Dispatch
    /// queue rather than the Swift concurrency pool, so checks stuck on hung paths (at most
    /// `ShelfLedger.maximumChecksInFlight`) cannot starve the pool's few threads.
    static func find(_ path: String, bookmark: Data?) async -> ShelfFinding? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: locate(path, bookmark: bookmark))
            }
        }
    }

    private static func locate(_ path: String, bookmark: Data?) -> ShelfFinding? {
        // Never asks the user anything and never mounts a volume.
        var isStale = false
        let followed = bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale).path
        }
        var found = item(at: path)
        // A file at the shelved path is the shelved file, even if it is not the one the bookmark
        // was made for: many apps save by putting a new file in the old one's place. A rename that
        // changes only the name's case leaves the old path working, so that one is followed too.
        if let followed, followed != path, !ShelfFile.isInTrash(followed),
           found == nil || followed.caseInsensitiveCompare(path) == .orderedSame {
            found = item(at: followed)
        }
        guard let item = found else { return nil }
        if followed != nil, !isStale, item.path == path { return ShelfFinding(item: item, bookmark: bookmark) }
        // Lilt is not sandboxed, so the bookmark needs no security scope.
        let url = URL(fileURLWithPath: item.path, isDirectory: item.isDirectory)
        return ShelfFinding(item: item, bookmark: (try? url.bookmarkData(options: .withoutImplicitSecurityScope)) ?? bookmark)
    }

    private static func item(at path: String) -> ShelfItem? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory.boolValue)
        return ShelfItem(path: path, name: url.lastPathComponent, isDirectory: isDirectory.boolValue,
                         link: isDirectory.boolValue ? nil : ClipboardShelf.link(in: url))
    }
}
