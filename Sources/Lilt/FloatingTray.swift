import AppKit
import LiltCore
import SwiftUI

/// What a tile on the floating tray does with the files dropped on it.
enum TrayAction: Hashable, Identifiable {
    case keep, transform(FileTransformKind), airDrop, mail

    /// What suits files of these names, or most files when they are not known.
    static func fitting(_ names: [String]) -> [TrayAction] {
        [.keep] + FileTransformPlan.trayTransforms(for: names).map(TrayAction.transform) + [.airDrop, .mail]
    }

    var id: String {
        switch self {
        case .keep: "keep"
        case .transform(let kind): kind.id
        case .airDrop: "airDrop"
        case .mail: "mail"
        }
    }

    var title: String {
        switch self {
        case .keep: "Keep"
        case .transform(let kind): kind.shortTitle
        case .airDrop: "AirDrop"
        case .mail: "Mail"
        }
    }

    var symbol: String {
        switch self {
        case .keep: "tray.and.arrow.down.fill"
        case .transform(let kind): kind.symbol
        case .airDrop: "antenna.radiowaves.left.and.right"
        case .mail: "envelope.fill"
        }
    }

    var sharingService: NSSharingService.Name? {
        switch self {
        case .airDrop: .sendViaAirDrop
        case .mail: .composeEmail
        case .keep, .transform: nil
        }
    }

    /// The most files one drop may hand to this action. A larger drop is refused with an error
    /// on the tile rather than cut short. Keep has no limit: the shelf keeps the newest files.
    var maximumFiles: Int? { self == .keep ? nil : 1_000 }

    var isAvailable: Bool {
        switch self {
        case .airDrop, .mail: sharingService.flatMap(NSSharingService.init(named:)) != nil
        case .transform(.compress), .transform(.extractArchive): FileManager.default.isExecutableFile(atPath: FileCompressor.ditto)
        case .keep, .transform: true
        }
    }
}

/// The files that are being dragged, before they are dropped.
enum DraggedFiles {
    /// More of them would not change what the tray offers.
    private static let most = 100

    /// Their names, or none when those cannot be told in a frame or two. Finder names a file by a number that only its
    /// disk can turn into a name, and a disk can be asleep or gone, so the main thread does not wait for longer.
    @MainActor
    static func names(on pasteboard: NSPasteboard = NSPasteboard(name: .drag), within patience: TimeInterval = 0.03) -> [String] {
        let files = (pasteboard.pasteboardItems ?? []).prefix(most).compactMap { $0.string(forType: .fileURL).flatMap(NSURL.init(string:)) }
        guard !files.isEmpty else { return [] }
        let answer = Answer(), isDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            answer.names = files.compactMap { $0.filePathURL?.lastPathComponent }
            isDone.signal()
        }
        guard isDone.wait(timeout: .now() + patience) == .success, answer.names.count == files.count else { return [] }
        return answer.names
    }

    /// Written before the signal, and read only after it.
    private final class Answer: @unchecked Sendable { var names: [String] = [] }
}

/// What the tray's view reads.
@MainActor @Observable
final class TrayState {
    enum Status: Equatable {
        case idle, working
        /// With an optional short summary such as "Saved 58%".
        case done(String? = nil)
        /// With a short reason shown in place of the tile's title.
        case failed(String?)
    }

    var isShown = false
    var actions: [TrayAction] = TrayAction.fitting([])
    /// Two rows. Of an odd number of tiles the first row has one less, so its tiles, which matter more, are wider.
    var rows: [[TrayAction]] { [Array(actions.prefix(actions.count / 2)), Array(actions.dropFirst(actions.count / 2))] }
    var columns: Int { rows[1].count }
    var status: [TrayAction: Status] = [:]
    /// Files kept from this tray; once there are any, the tray shows them instead of its tiles.
    var kept: [ShelfItem] = []
    var keptOverflow = 0
    var motion = MotionSystem()
    var usesGlass = false
    var ambientGlow = true
    var accent: ActivityColor? = nil
    var companionSkin: CompanionSkin? = nil
}

/// The floating tray a shake or a held key summons: one parked, non-activating panel, shown centred on the
/// pointer and reused for every summon.
@MainActor
final class FloatingTray {
    static let cardSize = CGSize(width: 296, height: 214)
    /// Four tiles beside each other are as wide as three are in the ordinary card.
    static func cardSize(columns: Int) -> CGSize { columns > 3 ? CGSize(width: 380, height: cardSize.height) : cardSize }
    /// Room around the card for its shadow.
    static let margin: CGFloat = 30

    struct Look {
        var usesGlass = false
        var ambientGlow = true
        var accent: ActivityColor? = nil
        var companionSkin: CompanionSkin? = nil
    }

    /// Adds files to the shelf; returns the ones it kept.
    var keep: ([URL]) -> [URL] = { _ in [] }
    /// Starts a transform, which puts what it makes on the shelf itself, and tells how it ended.
    var transform: (FileTransformKind, [URL], @escaping (FileTransformResult) -> Void) -> Void = { _, _, _ in }
    /// The names of the files being dragged.
    var names: () -> [String] = { DraggedFiles.names() }
    var motion: () -> MotionSystem = { MotionSystem() }
    var look: () -> Look = { Look() }

    private let state = TrayState()
    private var panel: TrayPanel?
    var captureHiding = CaptureHiding.nothing {
        didSet { panel?.hideFromCapture(captureHiding.hides(isPrivate: true)) }
    }
    /// Each summon is a new presentation; late UI work from an earlier one is ignored, but its
    /// accepted drops still complete.
    private var drops = TrayDrops()
    private var presence = TrayPresence()
    private var receivedDrop = false
    private var pointerInside = false
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var outsideClickMonitor: Any?

    func show(at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        drops.present()
        receivedDrop = false
        cancelHide()
        orderOutWork?.cancel()
        watchOutsideClicks(false)

        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(origin: .zero, size: Self.cardSize)
        let fitting = TrayAction.fitting(names()).filter(\.isAvailable)
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { state.actions = fitting }
        let card = FloatingPlacement.frame(size: Self.cardSize(columns: state.columns), centeredOn: point, within: bounds)
        let frame = card.insetBy(dx: -Self.margin, dy: -Self.margin)
        pointerInside = card.contains(NSEvent.mouseLocation)

        let currentLook = look()
        withTransaction(quiet) {
            state.motion = motion()
            state.usesGlass = currentLook.usesGlass
            state.ambientGlow = currentLook.ambientGlow
            state.accent = currentLook.accent
            state.companionSkin = currentLook.companionSkin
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
        let close = state.motion.spring(.close)
        if state.motion.reduceMotion {
            withAnimation(.easeOut(duration: 0.12)) { state.isShown = false }
        } else {
            withAnimation(.spring(response: close.response * 0.65, dampingFraction: close.dampingRatio)) { state.isShown = false }
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.presence.isCurrent(generation) else { return }
                self.panel?.orderOut(nil)
            }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// The drag that summoned the tray is over. Without a drop on the tray, it leaves, even if the
    /// button came up before the tray's first frame.
    func dragEnded() {
        guard presence.isShown else { return }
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
            let kept = keep(urls)
            guard !kept.isEmpty else {
                finish(action, ticket, ok: false)
                return
            }
            // The files are on the shelf; a tray summoned or hidden since then has nothing to show.
            guard drops.complete(ticket), presence.isShown else { return }
            let items = kept.map { ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
            let spring = state.motion.spring(.content)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) {
                state.status[action] = .done()
                // The shelf keeps the newest files, which come last in a drop.
                state.kept = Array(items.suffix(4))
                state.keptOverflow = max(0, items.count - 4)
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
        case .transform(let kind):
            // The files are known only now when their names were not.
            let unzips = kind == .compress && FileTransformPlan.shouldExtractArchive(for: urls.map(\.lastPathComponent))
            start(unzips ? .extractArchive : kind, urls, for: action, ticket)
        }
    }

    /// How long the tray stays for a transform. A longer one goes on in the island, which shows it by then.
    static let transformPatience: TimeInterval = 1.5

    private func start(_ kind: FileTransformKind, _ urls: [URL], for action: TrayAction, _ ticket: TrayDrops.Ticket) {
        transform(kind, urls) { [weak self] result in
            switch result {
            case .made(_, let summary, _): self?.finish(action, ticket, ok: true, note: summary)
            case .read(let reading): self?.finish(action, ticket, ok: true, note: reading.title)
            case .nothing(let refusals): self?.finish(action, ticket, ok: false, reason: FileTransformPlan.shortRefusal(kind, because: refusals))
            }
        }
        // One with something to look at is in the island from the start.
        DispatchQueue.main.asyncAfter(deadline: .now() + (kind.hasPage ? 0.35 : Self.transformPatience)) { [weak self] in
            self?.finish(action, ticket, ok: true, note: "In the notch")
        }
    }

    /// Completes an accepted drop, showing its result only if its tray is still on screen.
    private func finish(_ action: TrayAction, _ ticket: TrayDrops.Ticket, ok: Bool, note: String? = nil, reason: String? = nil) {
        guard drops.complete(ticket) else { return }
        finish(action, ok: ok, note: note, reason: reason)
    }

    /// Shows the tile's result, then fades the tray out.
    private func finish(_ action: TrayAction, ok: Bool, note: String? = nil, reason: String? = nil) {
        withAnimation(.easeOut(duration: 0.15)) { state.status[action] = ok ? .done(note) : .failed(reason) }
        scheduleHide(after: ok ? (note == nil ? 0.8 : 1.5) : (reason == nil ? 1.4 : 2))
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
        panel.hideFromCapture(captureHiding.hides(isPrivate: true))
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
final class TrayPanel: NSPanel, CapturedByRule {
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

    /// Runs on a Dispatch queue rather than the Swift concurrency pool: copying and waiting for
    /// `ditto` can take minutes, or never end on a dead network volume. There is no limit on how
    /// many run, since each is a drop the user made and one stuck volume must not hold up the next.
    static func zip(_ urls: [URL]) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: run(urls) != nil) }
        }
    }

    /// One file or folder becomes `Name.zip`. Several are cloned into an `Archive` folder first
    /// (`ditto` archives one source), each under a distinct name, which becomes `Archive.zip`.
    /// `--keepParent` keeps a folder's own name at the top of the archive; for a single file it
    /// would add the file's parent folder instead, so a file is archived without it.
    static func run(_ urls: [URL], control: FileWorkControl = FileWorkControl(), or fallback: URL? = nil) -> MadeFile? {
        guard let first = urls.first else { return nil }
        let fileManager = FileManager.default
        let folder = first.deletingLastPathComponent()
        guard let work = privateDirectory(near: folder) else { return nil }
        // Staging, partial output and an archive that could not be placed all go with it.
        defer { StagingFolders.shared.remove(work) }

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
                    guard !control.isStopped else { return nil }
                    try fileManager.copyItem(at: url, to: source.appendingPathComponent(name))
                }
            } catch {
                return nil
            }
        }

        let archive = work.appendingPathComponent("archive.zip")
        guard runDitto(["-c", "-k", "--sequesterRsrc"] + (keepParent ? ["--keepParent"] : []) + [source.path, archive.path], control: control)
        else { return nil }
        return place(archive, in: folder, as: "\(base).zip", or: fallback)
    }

    /// Whether `ditto` finished its work. It does not when the work is stopped.
    static func runDitto(_ arguments: [String], control: FileWorkControl) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ditto)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        control.step(cancel: { process.terminate() }) { process.waitUntilExit() }
        return process.terminationStatus == 0 && !control.isStopped
    }

    /// A folder only this user can read, on the destination's volume when possible so the
    /// finished file can be renamed into place. `StagingFolders` removes it.
    static func privateDirectory(near folder: URL) -> URL? {
        let fileManager = FileManager.default
        if let url = try? fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            do {
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
                StagingFolders.shared.opened(url)
                return url
            } catch {
                try? fileManager.removeItem(at: url)
            }
        }
        var template = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("lilt-zip-XXXXXX").utf8CString)
        // mkdtemp creates the folder with mode 0700.
        guard let path = mkdtemp(&template) else { return nil }
        let url = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        StagingFolders.shared.opened(url)
        return url
    }

    /// Whether a disk has no room for `bytes` more. Asked only after a file could not be written, to say why.
    static func isFull(_ folder: URL, for bytes: Int64) -> Bool {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return false }
        // Some servers name numbers that no whole number holds.
        return Double(info.f_bavail) * Double(info.f_bsize) < Double(max(bytes, 1 << 20))
    }

    /// Moves a finished file or folder into `folder`, or into `fallback` when it finds no place there.
    static func place(_ staged: URL, in folder: URL, as name: String, or fallback: URL?) -> MadeFile? {
        if let url = place(staged, in: folder, as: name) { return url }
        guard let fallback, FileManager.default.fileExists(atPath: staged.path),
              (try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)) != nil else { return nil }
        return place(staged, in: fallback, as: name)
    }

    /// Moves `staged` (file or folder) into `folder` under the first unused numbered `name`, keeping the identity it had before anyone could replace it.
    static func place(_ staged: URL, in folder: URL, as name: String) -> MadeFile? {
        guard let made = MadeFile(staged) else { return nil }
        for n in 1...10_000 {
            let destination = folder.appendingPathComponent(FileNaming.numbered(name, n))
            if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
                return made.moved(to: destination)
            }
            switch errno {
            case EEXIST:
                continue
            case ENOTSUP:
                // A stick in exFAT, among others, cannot promise to replace nothing. `moveItem` looks first.
                guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
                return (try? FileManager.default.moveItem(at: staged, to: destination)) == nil ? nil : made.moved(to: destination)
            case EXDEV:
                guard (try? staged.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    guard let job = PartialArchiveLedger.shared.copy(staged, into: folder) else { return nil }
                    defer { job.finish() }
                    return job.publish(as: name)
                }
                // Copied beside its place first: under its own name it is never seen half there.
                let copy = folder.appendingPathComponent(".lilt-\(UUID().uuidString)", isDirectory: true)
                StagingFolders.shared.opened(copy)
                defer { StagingFolders.shared.remove(copy) }
                guard (try? FileManager.default.copyItem(at: staged, to: copy)) != nil else { return nil }
                return place(copy, in: folder, as: name)
            default:
                return nil
            }
        }
        return nil
    }
}
