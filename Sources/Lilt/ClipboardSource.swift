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

    nonisolated static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lilt", isDirectory: true)
    }

    nonisolated static var defaultImageDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.lilt.Lilt/ClipboardHistory", isDirectory: true)
    }

    var content: ClipboardContent { ledger.content }

    init(pasteboard: NSPasteboard = .general,
         storageDirectory: URL = defaultStorageDirectory,
         imageDirectory: URL = defaultImageDirectory) {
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
        let savedScratchpad = loadScratchpad()
        send(.launch(items: savedItems, scratchpad: savedScratchpad))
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

    @discardableResult
    func copy(_ id: UUID) -> Bool {
        var copied = false
        for effect in ledger.reduce(.copy(id), now: Date()) {
            if case .copyToPasteboard(let item) = effect {
                copied = writeToPasteboard(item)
            } else {
                perform(effect)
            }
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

    private func send(_ event: ClipboardEvent) {
        for effect in ledger.reduce(event, now: Date()) {
            perform(effect)
        }
    }

    private func perform(_ effect: ClipboardEffect) {
        switch effect {
        case .publish(let content):
            guard !stopped else { return }
            host?.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                  content: .clipboard(content), startedAt: Date()), alert: false)

        case .saveItems(let items):
            saveItems(items)

        case .saveScratchpad(let text):
            saveScratchpad(text)

        case .copyToPasteboard(let item):
            _ = writeToPasteboard(item)

        case .expireUndo(let number, let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.send(.undoExpired(number: number)) }
            }

        case .discardImagePaths(let paths):
            for path in paths {
                let url = URL(fileURLWithPath: path)
                guard url.deletingLastPathComponent().path == imageDirectory.path else { continue }
                try? FileManager.default.removeItem(at: url)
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

        if let imageItem = captureImage(sourceApp: appName, sourceBundleID: bundleID) {
            send(.captured(imageItem))
            return
        }

        guard let raw = pasteboard.string(forType: .string) else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let clampedText = String(raw.prefix(20_000))
        let kind = ClipboardClassifier.classify(text: clampedText)
        let item = ClipboardItem(kind: kind, text: clampedText, preview: ClipboardClassifier.makePreview(clampedText),
                                 sourceApp: appName, sourceBundleID: bundleID, copiedAt: Date())
        send(.captured(item))
    }

    private func captureImage(sourceApp: String?, sourceBundleID: String?) -> ClipboardItem? {
        guard let pbItem = pasteboard.pasteboardItems?.first else { return nil }
        let pngData: Data?
        if let direct = pbItem.data(forType: .png), !direct.isEmpty {
            pngData = direct
        } else if let tiff = pbItem.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff) {
            pngData = rep.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }
        guard let pngData, let rep = NSBitmapImageRep(data: pngData) else { return nil }
        let digest = SHA256.hash(data: pngData).map { String(format: "%02x", $0) }.joined()
        do {
            try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
            let fileURL = imageDirectory.appendingPathComponent("clip-\(UUID().uuidString).png")
            try pngData.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return ClipboardItem(
                kind: .image(pixelWidth: rep.pixelsWide, pixelHeight: rep.pixelsHigh),
                text: fileURL.path,
                preview: "Image \(rep.pixelsWide)×\(rep.pixelsHigh)",
                sourceApp: sourceApp,
                sourceBundleID: sourceBundleID,
                copiedAt: Date(),
                contentHash: digest
            )
        } catch {
            return nil
        }
    }

    @discardableResult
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

    private func loadItems() -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: itemsURL),
              let decoded = try? JSONDecoder().decode([ClipboardItem].self, from: data) else { return [] }
        return decoded.filter { item in
            if case .image = item.kind {
                return FileManager.default.fileExists(atPath: item.text)
            }
            return true
        }
    }

    private func saveItems(_ items: [ClipboardItem]) {
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: itemsURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: itemsURL.path)
        } catch {}
    }

    private func loadScratchpad() -> String {
        (try? String(contentsOf: scratchpadURL, encoding: .utf8)) ?? ""
    }

    private func saveScratchpad(_ text: String) {
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: scratchpadURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratchpadURL.path)
        } catch {}
    }
}
