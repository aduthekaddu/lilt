import AppKit
import LiltCore
import SwiftUI

/// What a tile on the floating tray does with the files dropped on it.
enum TrayAction: String, CaseIterable, Identifiable {
    case keep, airDrop, mail, compress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: "Keep"
        case .airDrop: "AirDrop"
        case .mail: "Mail"
        case .compress: "Compress"
        }
    }

    var symbol: String {
        switch self {
        case .keep: "tray.and.arrow.down.fill"
        case .airDrop: "antenna.radiowaves.left.and.right"
        case .mail: "envelope.fill"
        case .compress: "doc.zipper"
        }
    }

    var sharingService: NSSharingService.Name? {
        switch self {
        case .airDrop: .sendViaAirDrop
        case .mail: .composeEmail
        case .keep, .compress: nil
        }
    }

    /// The most files one drop may hand to this action. A larger drop is refused with an error
    /// on the tile rather than cut short. Keep has no limit: the shelf keeps the newest files.
    var maximumFiles: Int? { self == .keep ? nil : 1_000 }

    var isAvailable: Bool {
        switch self {
        case .keep: true
        case .airDrop, .mail: sharingService.flatMap(NSSharingService.init(named:)) != nil
        case .compress: FileManager.default.isExecutableFile(atPath: FileCompressor.ditto)
        }
    }
}

/// What the tray's view reads.
@MainActor @Observable
final class TrayState {
    enum Status: Equatable {
        case idle, working, done
        /// With a short reason shown in place of the tile's title.
        case failed(String?)
    }

    var isShown = false
    var actions: [TrayAction] = TrayAction.allCases
    var status: [TrayAction: Status] = [:]
    /// Files kept from this tray; once there are any, the tray shows them instead of its tiles.
    var kept: [ShelfItem] = []
    var keptOverflow = 0
    var motion = MotionSystem()
}

/// The floating tray a shake summons: one parked, non-activating panel, shown centred on the
/// pointer and reused for every summon.
@MainActor
final class FloatingTray {
    static let cardSize = CGSize(width: 230, height: 210)
    /// Room around the card for its shadow.
    static let margin: CGFloat = 30

    /// Adds files to the shelf; returns whether any were kept.
    var keep: ([URL]) -> Bool = { _ in false }
    var motion: () -> MotionSystem = { MotionSystem() }

    private let state = TrayState()
    private var panel: TrayPanel?
    /// Each summon is a new presentation; late UI work from an earlier one is ignored, but its
    /// accepted drops still complete.
    private var drops = TrayDrops()
    private var presence = TrayPresence()
    private var receivedDrop = false
    private var pointerInside = false
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var outsideClickMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true && state.isShown }

    func show(at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        drops.present()
        receivedDrop = false
        cancelHide()
        orderOutWork?.cancel()
        watchOutsideClicks(false)

        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(origin: .zero, size: Self.cardSize)
        let card = FloatingPlacement.frame(size: Self.cardSize, centeredOn: point, within: bounds)
        let frame = card.insetBy(dx: -Self.margin, dy: -Self.margin)
        pointerInside = card.contains(NSEvent.mouseLocation)

        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            state.motion = motion()
            state.actions = TrayAction.allCases.filter(\.isAvailable)
            state.status = [:]
            state.kept = []
            state.keptOverflow = 0
            state.isShown = false
        }
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        let generation = presence.show()
        // The first frame is laid out hidden, so the spring has somewhere to start from. A hide
        // before this runs starts a new generation, so the reveal does nothing.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presence.isCurrent(generation) else { return }
            let spring = self.state.motion.spring(.hud)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) {
                self.state.isShown = true
            }
        }
    }

    func hide() {
        cancelHide()
        watchOutsideClicks(false)
        // Even with the panel already gone, a show still queued must not bring it back.
        let generation = presence.hide()
        guard let panel, panel.isVisible else { return }
        withAnimation(.easeOut(duration: 0.14)) { state.isShown = false }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.presence.isCurrent(generation) else { return }
                self.panel?.orderOut(nil)
            }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// The drag that summoned the tray is over. Without a drop on the tray, it leaves.
    func dragEnded() {
        guard isVisible else { return }
        let current = drops.presentation
        // The drop itself can arrive just after the mouse up that ended the drag.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.drops.presentation == current, !self.receivedDrop else { return }
            self.hide()
        }
    }

    // MARK: - Drops

    private func drop(_ action: TrayAction, _ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        receivedDrop = true
        cancelHide()
        if let limit = action.maximumFiles, providers.count > limit {
            // Refused, so the files snap back to where they came from.
            finish(action, ok: false, reason: "Over \(limit.formatted()) files")
            return false
        }
        state.status[action] = .working
        // The drop was accepted, so it always completes, even if a shake re-summons the tray
        // meanwhile; the ticket only decides whether its result is still shown.
        let ticket = drops.accept()
        // The shelf only ever looks at the newest few hundred files of a drop; the actions get all of them.
        let wanted = action == .keep ? Array(providers.suffix(4 * ShelfContent.maximumItems)) : providers
        URLCollector.load(wanted) { [weak self] urls in
            // Files that arrive after the time limit find the drop already finished.
            guard let self, self.drops.finishLoading(ticket) else { return }
            if action != .keep, urls.count != wanted.count {
                self.finish(action, ticket, ok: false, reason: "Not all files")
                return
            }
            self.perform(action, urls, ticket)
        }
        // A provider that never answers would otherwise hold the drop, and the tray, forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingLimit) { [weak self] in
            guard let self, self.drops.finishLoading(ticket) else { return }
            self.finish(action, ticket, ok: false, reason: "Couldn't read the files")
        }
        return true
    }

    /// How long a drop's files may take to arrive before the drop fails.
    static let loadingLimit: TimeInterval = 10

    private func perform(_ action: TrayAction, _ urls: [URL], _ ticket: TrayDrops.Ticket) {
        guard !urls.isEmpty else {
            finish(action, ticket, ok: false)
            return
        }
        switch action {
        case .keep:
            guard keep(urls) else {
                finish(action, ticket, ok: false)
                return
            }
            // The files are on the shelf; a tray summoned or hidden since then has nothing to show.
            guard drops.complete(ticket), presence.isShown else { return }
            let items = urls.map { ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
            let spring = state.motion.spring(.content)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) {
                state.status[action] = .done
                // The shelf keeps the newest files, which come last in a drop.
                state.kept = Array(items.suffix(4))
                state.keptOverflow = max(0, min(items.count, ShelfContent.maximumItems) - 4)
            }
            // Kept files stay until the pointer has been away for a while or the user clicks elsewhere.
            watchOutsideClicks(true)
            pointerInside = panel.map { $0.frame.insetBy(dx: Self.margin, dy: Self.margin).contains(NSEvent.mouseLocation) } ?? false
            if !pointerInside { scheduleHide(after: 1.5) }
        case .airDrop, .mail:
            guard let name = action.sharingService, let service = NSSharingService(named: name),
                  service.canPerform(withItems: urls) else {
                finish(action, ticket, ok: false)
                return
            }
            // AirDrop's sheet belongs to Lilt; without activation it opens behind the frontmost app.
            if action == .airDrop { NSApp.activate(ignoringOtherApps: true) }
            service.perform(withItems: urls)
            finish(action, ticket, ok: true)
        case .compress:
            Task {
                let ok = await FileCompressor.zip(urls)
                self.finish(action, ticket, ok: ok)
            }
        }
    }

    /// Completes an accepted drop, showing its result only if its tray is still on screen.
    private func finish(_ action: TrayAction, _ ticket: TrayDrops.Ticket, ok: Bool, reason: String? = nil) {
        guard drops.complete(ticket) else { return }
        finish(action, ok: ok, reason: reason)
    }

    /// Shows the tile's result, then fades the tray out.
    private func finish(_ action: TrayAction, ok: Bool, reason: String? = nil) {
        withAnimation(.easeOut(duration: 0.15)) { state.status[action] = ok ? .done : .failed(reason) }
        scheduleHide(after: ok ? 0.8 : (reason == nil ? 1.4 : 2))
    }

    // MARK: - Leaving

    private func scheduleHide(after delay: TimeInterval) {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    private func pointerMoved(inside: Bool) {
        pointerInside = inside
        guard !state.kept.isEmpty, state.isShown else { return }
        if inside { cancelHide() } else { scheduleHide(after: 1.5) }
    }

    /// Clicks on the tray itself are not seen by a global monitor, so any click it sees is elsewhere.
    private func watchOutsideClicks(_ on: Bool) {
        if on, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            }
        } else if !on, let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func makePanel() -> TrayPanel {
        let size = CGSize(width: Self.cardSize.width + 2 * Self.margin, height: Self.cardSize.height + 2 * Self.margin)
        let panel = TrayPanel(frame: NSRect(origin: .zero, size: size))
        let view = FloatingTrayView(state: state) { [weak self] action, providers in
            self?.drop(action, providers) ?? false
        }
        let host = TrayHostView(content: view, margin: Self.margin)
        host.onPointer = { [weak self] inside in self?.pointerMoved(inside: inside) }
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

/// Reads every provider's file URL at once and reports them, in drop order, on the main thread
/// once all have answered. A provider that never answers means no report; callers bound the wait.
@MainActor
final class URLCollector {
    private var results: [URL?]
    private var answered: [Bool]
    private var remaining: Int
    private var completion: (([URL]) -> Void)?

    private init(count: Int, completion: @escaping ([URL]) -> Void) {
        results = Array(repeating: nil, count: count)
        answered = Array(repeating: false, count: count)
        remaining = count
        self.completion = completion
    }

    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let collector = URLCollector(count: providers.count, completion: completion)
        guard !providers.isEmpty else { return collector.finish() }
        for (index, provider) in providers.enumerated() {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { collector.record(url, at: index) }
                }
            }
        }
    }

    private func record(_ url: URL?, at index: Int) {
        // A provider answers once; a second answer changes nothing.
        guard !answered[index] else { return }
        answered[index] = true
        results[index] = url.flatMap { $0.isFileURL ? $0 : nil }
        remaining -= 1
        if remaining == 0 { finish() }
    }

    private func finish() {
        let completion = self.completion
        self.completion = nil
        completion?(results.compactMap { $0 })
    }
}

/// Borderless, non-activating and above ordinary windows, like the island's panel.
final class TrayPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosts the tray's SwiftUI view and reports the pointer entering and leaving the card.
final class TrayHostView: NSView {
    private let hosting: FirstMouseHostingView<FloatingTrayView>
    private let margin: CGFloat
    private var trackingArea: NSTrackingArea?
    var onPointer: ((Bool) -> Void)?

    init(content: FloatingTrayView, margin: CGFloat) {
        hosting = FirstMouseHostingView(rootView: content)
        self.margin = margin
        super.init(frame: .zero)
        wantsLayer = true
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds.insetBy(dx: margin, dy: margin),
                                  options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Zips files next to the first one with `ditto`, off the main thread. All work happens in a
/// private folder; only a finished archive is moved out, under a name no file has yet.
enum FileCompressor {
    static let ditto = "/usr/bin/ditto"

    static func zip(_ urls: [URL]) async -> Bool {
        await Task.detached(priority: .userInitiated) { run(urls) }.value
    }

    /// One file or folder becomes `Name.zip`. Several are cloned into an `Archive` folder first
    /// (`ditto` archives one source), each under a distinct name, which becomes `Archive.zip`.
    /// `--keepParent` keeps a folder's own name at the top of the archive; for a single file it
    /// would add the file's parent folder instead, so a file is archived without it.
    private static func run(_ urls: [URL]) -> Bool {
        guard let first = urls.first else { return false }
        let fileManager = FileManager.default
        let folder = first.deletingLastPathComponent()
        guard let work = privateDirectory(near: folder) else { return false }
        // Staging, partial output and an archive that could not be placed all go with it.
        defer { try? fileManager.removeItem(at: work) }

        let source: URL
        let base: String
        var keepParent = true
        if urls.count == 1 {
            keepParent = (try? first.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            source = first
            base = first.deletingPathExtension().lastPathComponent
        } else {
            source = work.appendingPathComponent("Archive", isDirectory: true)
            base = "Archive"
            do {
                try fileManager.createDirectory(at: source, withIntermediateDirectories: false)
                for (url, name) in Swift.zip(urls, FileNaming.uniqueNames(urls.map(\.lastPathComponent))) {
                    try fileManager.copyItem(at: url, to: source.appendingPathComponent(name))
                }
            } catch {
                return false
            }
        }

        let archive = work.appendingPathComponent("archive.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ditto)
        process.arguments = ["-c", "-k", "--sequesterRsrc"] + (keepParent ? ["--keepParent"] : []) + [source.path, archive.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return false }
        return place(archive, in: folder, as: "\(base).zip")
    }

    /// A folder only this user can read, on the destination's volume when possible so the
    /// finished archive can be renamed into place.
    private static func privateDirectory(near folder: URL) -> URL? {
        let fileManager = FileManager.default
        if let url = try? fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            do {
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
                return url
            } catch {
                try? fileManager.removeItem(at: url)
            }
        }
        var template = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("lilt-zip-XXXXXX").utf8CString)
        // mkdtemp creates the folder with mode 0700.
        guard let path = mkdtemp(&template) else { return nil }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    enum Published {
        case placed, otherVolume, failed
    }

    /// Moves `archive` into `folder` as `name`, `name 2`, ..., never replacing a file. A visible
    /// name only ever points to a complete archive: across volumes the archive is first copied
    /// to a hidden file beside the destination, which is then renamed into place the same way.
    private static func place(_ archive: URL, in folder: URL, as name: String) -> Bool {
        switch publish(archive.path, in: folder, as: name) {
        case .placed:
            return true
        case .failed:
            return false
        case .otherVolume:
            guard let partial = copyBeside(archive, in: folder) else { return false }
            defer { PartialArchiveLedger.shared.forget(partial) }
            if publish(partial, in: folder, as: name) == .placed { return true }
            unlink(partial)
            return false
        }
    }

    /// Renames `path` to the first name in `folder` that does not exist at the moment of the rename.
    static func publish(_ path: String, in folder: URL, as name: String) -> Published {
        for n in 1...10_000 {
            let destination = folder.appendingPathComponent(FileNaming.numbered(name, n)).path
            if renamex_np(path, destination, UInt32(RENAME_EXCL)) == 0 { return .placed }
            switch errno {
            case EEXIST: continue
            case EXDEV: return .otherVolume
            default: return .failed
            }
        }
        return .failed
    }

    /// Copies `archive` to a new hidden file in `folder` (so on its volume) and returns its path,
    /// or nil, with nothing left behind, if any part of the copy fails. The file is recorded in
    /// `PartialArchiveLedger` from the moment it exists; the caller forgets it once it is
    /// published or removed.
    static func copyBeside(_ archive: URL, in folder: URL) -> String? {
        var template = Array(folder.appendingPathComponent(PartialArchives.prefix + "XXXXXX").path.utf8CString)
        // mkstemp creates the file exclusively; nothing else can have that name.
        let out = mkstemp(&template)
        guard out >= 0 else { return nil }
        let path = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        PartialArchiveLedger.shared.record(path)
        let input = open(archive.path, O_RDONLY)
        var ok = input >= 0
        // mkstemp makes the file private. The archive takes the mode `ditto` gave it, which
        // already reflects the user's umask, as any file they create would.
        var info = stat()
        ok = ok && fstat(input, &info) == 0
        ok = ok && fcopyfile(input, out, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
        if input >= 0 { close(input) }
        ok = ok && fchmod(out, info.st_mode & 0o777) == 0 && fsync(out) == 0
        ok = close(out) == 0 && ok
        guard ok else {
            unlink(path)
            PartialArchiveLedger.shared.forget(path)
            return nil
        }
        return path
    }
}

/// Owns the hidden partial archives on disk. Each is recorded (and saved) as soon as it is
/// created and forgotten once published or removed. The saved array stays until unlink succeeds
/// or the file is confirmed absent on a mounted volume, so an unavailable volume can be retried.
/// Only a recorded path that still names a regular `.lilt-archive-` file is ever unlinked.
final class PartialArchiveLedger: @unchecked Sendable {
    static let shared = PartialArchiveLedger()
    private static let key = "partialArchives"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var archives: PartialArchives

    private struct Batch {
        let partials: [String]
        let ineligible: [String]
    }

    private enum Cleanup {
        case forget
        case retry
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        archives = PartialArchives(saved: defaults.stringArray(forKey: Self.key) ?? [])
    }

    func record(_ path: String) {
        change { $0.record(path) }
    }

    func forget(_ path: String) {
        change { $0.forget(path) }
    }

    /// Removes what an earlier run left behind, off the main thread.
    func removeLeftovers() {
        let batch = leftoverBatch()
        batch.ineligible.forEach(forgetLeftover)
        guard !batch.partials.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for path in batch.partials where self.stillLeftover(path) {
                if Self.cleanupOutcome(path) == .forget { self.forgetLeftover(path) }
            }
        }
    }

    /// Removes this run's unfinished copies; called as the app quits.
    func removeLive() {
        let batch = liveBatch()
        batch.ineligible.forEach(forget)
        for path in batch.partials where stillLive(path) {
            if Self.cleanupOutcome(path) == .forget { forget(path) }
        }
    }

    /// A directory at `/Volumes/<name>` can outlive the eject. The volume is mounted only when
    /// `statfs` names this path as the mount point. `lstat` refuses a symlink placed there.
    static func isVolumeMounted(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return false }
        let mounted = withUnsafeBytes(of: fs.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return mounted == path
    }

    @discardableResult
    private func change<T>(_ body: (inout PartialArchives) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let result = body(&archives)
        let saved = archives.saved
        if saved.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(saved, forKey: Self.key) }
        return result
    }

    private func read<T>(_ body: (PartialArchives) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(archives)
    }

    private func leftoverBatch() -> Batch {
        read { archives in
            let paths = archives.leftovers.subtracting(archives.live)
            return Batch(partials: paths.filter(PartialArchives.isPartial).sorted(),
                         ineligible: paths.filter { !PartialArchives.isPartial($0) }.sorted())
        }
    }

    private func liveBatch() -> Batch {
        read { archives in
            Batch(partials: archives.live.filter(PartialArchives.isPartial).sorted(),
                  ineligible: archives.live.filter { !PartialArchives.isPartial($0) }.sorted())
        }
    }

    private func stillLeftover(_ path: String) -> Bool {
        read { $0.leftovers.contains(path) && !$0.live.contains(path) }
    }

    private func stillLive(_ path: String) -> Bool {
        read { $0.live.contains(path) }
    }

    /// Drops one earlier-run path. A path this run has since recorded stays in `live`.
    private func forgetLeftover(_ path: String) {
        change { archives in
            guard archives.leftovers.contains(path), !archives.live.contains(path) else { return }
            archives.forget(path)
        }
    }

    /// Unlinks `path` only when `lstat` shows a regular file, never a directory or a final symlink.
    /// Any other outcome stays in the ledger.
    private static func cleanupOutcome(_ path: String) -> Cleanup {
        guard PartialArchives.isPartial(path) else { return .forget }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { return .retry }
            if unlink(path) == 0 || errno == ENOENT { return .forget }
            return .retry
        }
        guard errno == ENOENT else { return .retry }
        if let root = volumeRoot(path), !isVolumeMounted(root) { return .retry }
        return confirmedAbsent(path) ? .forget : .retry
    }

    private static func volumeRoot(_ path: String) -> String? {
        let parts = (path as NSString).pathComponents
        guard parts.count >= 4, parts[0] == "/", parts[1] == "Volumes" else { return nil }
        let name = parts[2]
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return "/Volumes/\(name)"
    }

    private static func confirmedAbsent(_ path: String) -> Bool {
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty {
            var info = stat()
            if lstat(current, &info) == 0 { return info.st_mode & S_IFMT == S_IFDIR }
            guard errno == ENOENT, current != "/" else { return false }
            let parent = (current as NSString).deletingLastPathComponent
            guard parent != current else { return false }
            current = parent
        }
        return false
    }
}
