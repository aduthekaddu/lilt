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
        case idle, working, done, failed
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
    /// Bumped on every summon so late work from an earlier one is ignored.
    private var summon = 0
    private var receivedDrop = false
    private var pointerInside = false
    private var hideWork: DispatchWorkItem?
    private var orderOutWork: DispatchWorkItem?
    private var outsideClickMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true && state.isShown }

    func show(at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        summon += 1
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
        let current = summon
        // The first frame is laid out hidden, so the spring has somewhere to start from.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.summon == current else { return }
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
        let current = summon
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.summon == current, !self.state.isShown else { return }
                self.panel?.orderOut(nil)
            }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// The drag that summoned the tray is over. Without a drop on the tray, it leaves.
    func dragEnded() {
        guard isVisible else { return }
        let current = summon
        // The drop itself can arrive just after the mouse up that ended the drag.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.summon == current, !self.receivedDrop else { return }
            self.hide()
        }
    }

    // MARK: - Drops

    private func drop(_ action: TrayAction, _ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        receivedDrop = true
        cancelHide()
        state.status[action] = .working
        let current = summon
        Task { [weak self] in
            let urls = await Self.fileURLs(providers)
            guard let self, self.summon == current else { return }
            self.perform(action, urls)
        }
        return true
    }

    private func perform(_ action: TrayAction, _ urls: [URL]) {
        guard !urls.isEmpty else {
            finish(action, ok: false)
            return
        }
        switch action {
        case .keep:
            guard keep(urls) else {
                finish(action, ok: false)
                return
            }
            let items = urls.map { ShelfItem(path: $0.path, name: $0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
            let spring = state.motion.spring(.content)
            withAnimation(.spring(response: spring.response, dampingFraction: spring.dampingRatio)) {
                state.status[action] = .done
                state.kept = Array(items.prefix(4))
                state.keptOverflow = max(0, items.count - 4)
            }
            // Kept files stay until the pointer has been away for a while or the user clicks elsewhere.
            watchOutsideClicks(true)
            pointerInside = panel.map { $0.frame.insetBy(dx: Self.margin, dy: Self.margin).contains(NSEvent.mouseLocation) } ?? false
            if !pointerInside { scheduleHide(after: 1.5) }
        case .airDrop, .mail:
            guard let name = action.sharingService, let service = NSSharingService(named: name),
                  service.canPerform(withItems: urls) else {
                finish(action, ok: false)
                return
            }
            // AirDrop's sheet belongs to Lilt; without activation it opens behind the frontmost app.
            if action == .airDrop { NSApp.activate(ignoringOtherApps: true) }
            service.perform(withItems: urls)
            finish(action, ok: true)
        case .compress:
            let current = summon
            Task { [weak self] in
                let ok = await FileCompressor.zip(urls)
                guard let self, self.summon == current else { return }
                self.finish(action, ok: ok)
            }
        }
    }

    /// Shows the tile's result, then fades the tray out.
    private func finish(_ action: TrayAction, ok: Bool) {
        withAnimation(.easeOut(duration: 0.15)) { state.status[action] = ok ? .done : .failed }
        scheduleHide(after: ok ? 0.8 : 1.4)
    }

    private nonisolated static func fileURLs(_ providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers.prefix(4 * ShelfContent.maximumItems) {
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

/// Zips files next to the first one with `ditto`, off the main thread.
enum FileCompressor {
    static let ditto = "/usr/bin/ditto"

    static func zip(_ urls: [URL]) async -> Bool {
        await Task.detached(priority: .userInitiated) { run(urls) }.value
    }

    /// One file or folder becomes `Name.zip`. Several are cloned into a temporary `Archive`
    /// folder first (`ditto` archives one source), which becomes `Archive.zip`.
    private static func run(_ urls: [URL]) -> Bool {
        guard let first = urls.first else { return false }
        let fileManager = FileManager.default
        let folder = first.deletingLastPathComponent()
        var source = first
        var staging: URL?
        defer { if let staging { try? fileManager.removeItem(at: staging) } }
        if urls.count > 1 {
            let temporary = fileManager.temporaryDirectory.appendingPathComponent("lilt-zip-\(UUID().uuidString)", isDirectory: true)
            staging = temporary
            source = temporary.appendingPathComponent("Archive", isDirectory: true)
            do {
                try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
                var names = Set<String>()
                for url in urls where names.insert(url.lastPathComponent).inserted {
                    try fileManager.copyItem(at: url, to: source.appendingPathComponent(url.lastPathComponent))
                }
            } catch {
                return false
            }
        }
        let destination = uniqueURL(in: folder, base: source.deletingPathExtension().lastPathComponent)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ditto)
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// `Name.zip`, or `Name 2.zip` and so on if that exists.
    private static func uniqueURL(in folder: URL, base: String) -> URL {
        var candidate = folder.appendingPathComponent("\(base).zip")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(n).zip")
            n += 1
        }
        return candidate
    }
}
