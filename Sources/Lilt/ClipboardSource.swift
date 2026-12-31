import AppKit
import CryptoKit
import Foundation
import LiltCore

/// Hybrid low-energy clipboard history and scratchpad adapter around `ClipboardLedger`.
///
/// Captures immediately on app switches and when the island opens, plus runs a coalesced
/// `NSPasteboard.changeCount` integer check (pausing while displays sleep and slowing in
/// Low Power Mode). Concealed, transient, and password-manager items are skipped before reading.
@MainActor
final class ClipboardSource: ActivitySource {
    private var host: ActivityHost?
    private var ledger = ClipboardLedger()
    private let pasteboard: NSPasteboard
    private let storageDirectory: URL
    private let imageDirectory: URL
    private var lastChangeCount: Int
    private var pollTimer: DispatchSourceTimer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isSleeping = false
    private var isLowPower = false
    private var stopped = true
    private var isHistorySaved = true

    /// Pictures are encoded, hashed and written here, one after the other: a large one takes long enough
    /// to be seen as a stutter on the main thread.
    private let imageQueue = DispatchQueue(label: "dev.lilt.clipboard-images", qos: .utility)

    /// A copy of the app under another bundle identifier keeps a history of its own, as it does its settings.
    nonisolated static func storageDirectory(bundleID: String?) -> URL {
        let name = bundleID.flatMap { $0 == releaseBundleID ? nil : $0 } ?? "Lilt"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }

    nonisolated static func imageDirectory(bundleID: String?) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(bundleID ?? releaseBundleID)/ClipboardHistory", isDirectory: true)
    }

    private nonisolated static let releaseBundleID = "dev.lilt.Lilt"

    var content: ClipboardContent { ledger.content }

    init(pasteboard: NSPasteboard = .general,
         storageDirectory: URL = storageDirectory(bundleID: Bundle.main.bundleIdentifier),
         imageDirectory: URL = imageDirectory(bundleID: Bundle.main.bundleIdentifier)) {
        self.pasteboard = pasteboard
        self.storageDirectory = storageDirectory
        self.imageDirectory = imageDirectory
        self.lastChangeCount = pasteboard.changeCount
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        lastChangeCount = pasteboard.changeCount
        let savedItems = loadItems()
        send(.launch(items: savedItems ?? [], scratchpad: loadScratchpad()))
        // A history that cannot be read may still name them.
        if savedItems != nil { sweepImages() }
        installObservers()
        rescheduleTimer()
    }

    func stop() {
        stopped = true
        pollTimer?.cancel()
        pollTimer = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        workspaceObservers.removeAll()
        host?.end(IslandModel.clipboardID)
    }

    func setLowPowerMode(_ lowPower: Bool) {
        guard isLowPower != lowPower else { return }
        isLowPower = lowPower
        if !stopped { rescheduleTimer() }
    }

    /// Reads the pasteboard immediately if its change counter advanced (called on island open or app switch).
    func refreshNow() {
        guard !stopped else { return }
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        captureCurrentPasteboard()
    }

    // MARK: - User Actions

    /// Whether it is on the pasteboard now.
    func copy(_ id: UUID) -> Bool {
        var copied = false
        for effect in ledger.reduce(.copy(id), now: Date()) {
            if case .copyToPasteboard(let item) = effect { copied = writeToPasteboard(item) } else { perform(effect) }
        }
        return copied
    }
    func togglePin(_ id: UUID) { send(.togglePin(id)) }
    func remove(_ id: UUID) { send(.remove(id)) }
    func clearUnpinned() { send(.clearUnpinned) }
    func undo() { send(.undo) }
    func toggleStack(_ id: UUID) { send(.toggleStack(id)) }
    func popStack() { send(.popStack) }
    func clearStack() { send(.clearStack) }
    func setMode(_ mode: ClipboardViewMode) { send(.setMode(mode)) }
    func updateScratchpad(_ text: String) { send(.updateScratchpad(text)) }
    func clearScratchpad() { send(.clearScratchpad) }
    func undoScratchpad() { send(.undoScratchpad) }

    func copyScratchpad() {
        let text = ledger.scratchpad
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastChangeCount = pasteboard.changeCount
        SoundEngine.shared.play(.drop)
    }

    // MARK: - Capture & Effects

    func send(_ event: ClipboardEvent) {
        for effect in ledger.reduce(event, now: Date()) { perform(effect) }
    }

    private func perform(_ effect: ClipboardEffect) {
        switch effect {
        case .publish(let content):
            guard !stopped else { return }
            host?.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                  content: .clipboard(content), startedAt: Date()), alert: false)

        case .saveItems(let items):
            isHistorySaved = saveItems(items)

        case .saveScratchpad(let text):
            _ = Self.write(Data(text.utf8), to: scratchpadURL)

        case .copyToPasteboard(let item):
            _ = writeToPasteboard(item)

        case .expireUndo(let number, let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.send(.undoExpired(number: number)) }
            }

        case .discardImagePaths(let paths):
            // The saved history may still name them. The next launch sweeps up those it does not.
            guard isHistorySaved else { return }
            for path in paths {
                let url = URL(fileURLWithPath: path)
                guard url.deletingLastPathComponent().path == imageDirectory.path else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Deletes the pictures that the history does not name, such as those a failed save left behind.
    private func sweepImages() {
        let kept = Set(ledger.retainedImagePaths.map { URL(fileURLWithPath: $0).lastPathComponent })
        imageQueue.async { [imageDirectory] in
            let files = (try? FileManager.default.contentsOfDirectory(at: imageDirectory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix(Self.imagePrefix) && !kept.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func captureCurrentPasteboard() {
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName

        // Privacy gate BEFORE reading any content off the pasteboard.
        guard !ClipboardFilter.shouldIgnore(pasteboardTypes: types, sourceBundleID: bundleID) else { return }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            let name = first.lastPathComponent
            let isDir = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? first.hasDirectoryPath
            let item = ClipboardItem(kind: .file(name: name, isDirectory: isDir), text: first.path, preview: name,
                                     sourceApp: appName, sourceBundleID: bundleID, copiedAt: Date())
            send(.captured(item))
            return
        }

        if captureImage(sourceApp: appName, sourceBundleID: bundleID) { return }

        guard let raw = pasteboard.string(forType: .string) else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let clampedText = String(raw.prefix(20_000))
        let kind = ClipboardClassifier.classify(text: clampedText)
        let item = ClipboardItem(kind: kind, text: clampedText, preview: ClipboardClassifier.makePreview(clampedText),
                                 sourceApp: appName, sourceBundleID: bundleID, copiedAt: Date())
        send(.captured(item))
    }

    /// Whether the pasteboard holds a picture. It joins the history once it is stored.
    private func captureImage(sourceApp: String?, sourceBundleID: String?) -> Bool {
        guard let copied = pasteboard.pasteboardItems?.first else { return false }
        let png = copied.data(forType: .png).flatMap { $0.isEmpty ? nil : $0 }
        guard let data = png ?? copied.data(forType: .tiff), !data.isEmpty else { return false }
        imageQueue.async { [weak self, imageDirectory] in
            guard let stored = Self.store(data, isPNG: png != nil, in: imageDirectory) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else {
                        // The history was turned off meanwhile.
                        try? FileManager.default.removeItem(at: stored.file)
                        return
                    }
                    self.send(.captured(ClipboardItem(
                        kind: .image(pixelWidth: stored.width, pixelHeight: stored.height), text: stored.file.path,
                        preview: "Image \(stored.width)×\(stored.height)", sourceApp: sourceApp, sourceBundleID: sourceBundleID,
                        copiedAt: Date(), contentHash: stored.hash)))
                }
            }
        }
        return true
    }

    private struct StoredImage: Sendable {
        let file: URL
        let width: Int, height: Int
        let hash: String
    }

    private nonisolated static let imagePrefix = "clip-"

    private nonisolated static func store(_ data: Data, isPNG: Bool, in directory: URL) -> StoredImage? {
        guard let rep = NSBitmapImageRep(data: data),
              let png = isPNG ? data : rep.representation(using: .png, properties: [:]) else { return nil }
        let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("\(imagePrefix)\(UUID().uuidString).png")
        guard write(png, to: file) else { return nil }
        return StoredImage(file: file, width: rep.pixelsWide, height: rep.pixelsHigh, hash: hash)
    }

    /// Only the owner can read the file.
    private nonisolated static func write(_ data: Data, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }

    private func writeToPasteboard(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .file(_, let isDir):
            let url = URL(fileURLWithPath: item.text, isDirectory: isDir)
            pasteboard.clearContents()
            guard pasteboard.writeObjects([url as NSURL]) else { return false }
        case .image:
            let url = URL(fileURLWithPath: item.text)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: .png) else { return false }
        case .link:
            pasteboard.clearContents()
            guard pasteboard.setString(item.text, forType: .string) else { return false }
            if let url = URL(string: item.text) {
                pasteboard.setString(url.absoluteString, forType: .URL)
            }
        case .text, .color, .code:
            pasteboard.clearContents()
            guard pasteboard.setString(item.text, forType: .string) else { return false }
        }
        // Prevent re-capturing our own copy-back as a brand new entry.
        lastChangeCount = pasteboard.changeCount
        SoundEngine.shared.play(.drop)
        return true
    }

    // MARK: - Observers & Coalesced Timer

    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshNow() }
            }
        )
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSleeping = true
                    self?.rescheduleTimer()
                }
            }
        )
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSleeping = false
                    self?.rescheduleTimer()
                    self?.refreshNow()
                }
            }
        )
    }

    private func rescheduleTimer() {
        pollTimer?.cancel()
        pollTimer = nil
        guard !stopped, !isSleeping else { return }
        let interval: TimeInterval = isLowPower ? 3.0 : 1.5
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshNow() }
        }
        timer.resume()
        pollTimer = timer
    }

    // MARK: - Persistence (owner-only 0o600 files)

    private var itemsURL: URL { storageDirectory.appendingPathComponent("clipboard-history.json") }
    private var scratchpadURL: URL { storageDirectory.appendingPathComponent("scratchpad.txt") }

    /// Nil when there is a history that cannot be read.
    private func loadItems() -> [ClipboardItem]? {
        guard FileManager.default.fileExists(atPath: itemsURL.path) else { return [] }
        guard let data = try? Data(contentsOf: itemsURL),
              let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) else { return nil }
        return decoded.filter { $0.cachedImagePath.map(FileManager.default.fileExists(atPath:)) ?? true }
    }

    private func saveItems(_ items: [ClipboardItem]) -> Bool {
        guard let data = try? JSONEncoder().encode(items) else { return false }
        return Self.write(data, to: itemsURL)
    }

    private func loadScratchpad() -> String {
        (try? String(contentsOf: scratchpadURL, encoding: .utf8)) ?? ""
    }
}
