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
        let current = drops.presentation
        // The first frame is laid out hidden, so the spring has somewhere to start from.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.drops.presentation == current else { return }
            let spring = self.state.motion.spring(.hud)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) {
                self.state.isShown = true
            }
        }
    }

    func hide() {
        cancelHide()
        watchOutsideClicks(false)
        guard let panel, panel.isVisible else { return }
        withAnimation(.easeOut(duration: 0.14)) { state.isShown = false }
        let current = drops.presentation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.drops.presentation == current, !self.state.isShown else { return }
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
        Task {
            let urls = await Self.fileURLs(wanted)
            if action != .keep, urls.count != wanted.count {
                self.finish(action, ticket, ok: false, reason: "Not all files")
                return
            }
            self.perform(action, urls, ticket)
        }
        return true
    }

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
            // The files are on the shelf; a tray summoned since then has nothing of this drop to show.
            guard drops.complete(ticket) else { return }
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

    private nonisolated static func fileURLs(_ providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        urls.reserveCapacity(providers.count)
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url, url.isFileURL { urls.append(url) }
        }
        return urls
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

    /// Moves `archive` into `folder` as `name`, `name 2`, ..., taking the first name that does
    /// not exist at the moment of the move. Never replaces a file.
    private static func place(_ archive: URL, in folder: URL, as name: String) -> Bool {
        for n in 1...10_000 {
            let destination = folder.appendingPathComponent(FileNaming.numbered(name, n)).path
            if renamex_np(archive.path, destination, UInt32(RENAME_EXCL)) == 0 { return true }
            switch errno {
            case EEXIST:
                continue
            case EXDEV:
                // Another volume: create the destination exclusively, then copy into it.
                let out = open(destination, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                if out < 0 {
                    if errno == EEXIST { continue }
                    return false
                }
                let input = open(archive.path, O_RDONLY)
                let copied = input >= 0 && fcopyfile(input, out, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
                if input >= 0 { close(input) }
                let closed = close(out) == 0
                if copied, closed { return true }
                unlink(destination)
                return false
            default:
                return false
            }
        }
        return false
    }
}
