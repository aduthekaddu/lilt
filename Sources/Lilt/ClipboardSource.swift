import AppKit
import CryptoKit
import Foundation
import LiltCore

/// Hybrid low-energy clipboard history and scratchpad adapter around `ClipboardLedger`.
///
/// Captures immediately on app switches and when the island opens, plus runs a coalesced
/// `NSPasteboard.changeCount` integer check (pausing while displays sleep and slowing in
/// Low Power Mode): macOS tells no one that something was copied. Concealed, transient, and
/// password-manager items are skipped before reading.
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
    /// The app in front since it was last told that this changed. What is on the pasteboard now was copied there.
    private var appInFront: SourceApp?
    private let frontApp: () -> SourceApp?
    /// What could not be written, tried again at the next look at the pasteboard and on quit.
    private var unsaved: [URL: Data] = [:]
    /// Files from before this launch that could not be read. They are put aside before anything takes their place.
    private var unreadable: Set<URL> = []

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

    struct SourceApp {
        var bundleID: String?
        var name: String?
    }

    var content: ClipboardContent { ledger.content }

    init(pasteboard: NSPasteboard = .general,
         storageDirectory: URL = storageDirectory(bundleID: Bundle.main.bundleIdentifier),
         imageDirectory: URL = imageDirectory(bundleID: Bundle.main.bundleIdentifier),
         frontApp: @escaping () -> SourceApp? = {
             NSWorkspace.shared.frontmostApplication.map { SourceApp(bundleID: $0.bundleIdentifier, name: $0.localizedName) }
         }) {
        self.pasteboard = pasteboard
        self.frontApp = frontApp
        self.storageDirectory = storageDirectory
        self.imageDirectory = imageDirectory
        self.lastChangeCount = pasteboard.changeCount
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        lastChangeCount = pasteboard.changeCount
        appInFront = frontApp()
        unreadable = []
        send(.launch(items: loadItems(), scratchpad: loadScratchpad()))
        sweepImages()
        installObservers()
        rescheduleTimer()
    }

    func stop() {
        saveAgain()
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
        // Something else can be copied while this reads. That is not what the privacy rules were asked about,
        // so it is dropped and read from the start.
        for _ in 0..<3 {
            let count = pasteboard.changeCount
            guard count != lastChangeCount else { return }
            lastChangeCount = count
            let clip = readPasteboard()
            guard pasteboard.changeCount == count else { continue }
            if let clip { keep(clip) }
            return
        }
    }

    /// Another app came to the front. What is on the pasteboard by now was copied in the one before it.
    func appChanged() {
        refreshNow()
        appInFront = frontApp()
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
    func clearUnpinned() {
        try? FileManager.default.removeItem(at: aside(itemsURL))
        send(.clearUnpinned)
    }
    func undo() { send(.undo) }
    func toggleStack(_ id: UUID) { send(.toggleStack(id)) }
    func popStack() { send(.popStack) }
    func clearStack() { send(.clearStack) }
    func setMode(_ mode: ClipboardViewMode) { send(.setMode(mode)) }
    func updateScratchpad(_ text: String) { send(.updateScratchpad(text)) }
    func clearScratchpad() { send(.clearScratchpad) }
    func undoScratchpad() { send(.undoScratchpad) }

    func copyScratchpad() {
        if !ledger.scratchpad.isEmpty { copyOwn(ledger.scratchpad) }
    }

    /// Text that Lilt itself hands over. It is no new clip, and stays out of the history.
    @discardableResult
    func copyOwn(_ text: String) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return false }
        lastChangeCount = pasteboard.changeCount
        SoundEngine.shared.play(.drop)
        return true
    }

    // MARK: - Capture & Effects

    func send(_ event: ClipboardEvent) {
        for effect in ledger.reduce(event, now: Date()) { perform(effect) }
        if content.isUnsaved == unsaved.isEmpty { send(.saved(unsaved.isEmpty)) }
    }

    private func perform(_ effect: ClipboardEffect) {
        switch effect {
        case .publish(let content):
            guard !stopped else { return }
            host?.upsert(Activity(id: IslandModel.clipboardID, source: "clipboard", priority: .background,
                                  content: .clipboard(content), startedAt: Date()), alert: false)

        case .saveItems(let items):
            if let data = try? JSONEncoder().encode(items) { save(data, to: itemsURL) }

        case .saveScratchpad(let text):
            save(Data(text.utf8), to: scratchpadURL)

        case .copyToPasteboard(let item):
            _ = writeToPasteboard(item)

        case .expireUndo(let number, let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.send(.undoExpired(number: number)) }
            }

        case .discardImagePaths(let paths):
            // The saved history may still name them. The next launch sweeps up those it does not.
            guard unsaved[itemsURL] == nil else { return }
            for path in paths {
                let url = URL(fileURLWithPath: path)
                guard url.deletingLastPathComponent().path == imageDirectory.path else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Deletes the pictures that the history does not name, such as those a failed save left behind. One that
    /// could not be read may still name them.
    private func sweepImages() {
        guard unreadable.isEmpty else { return }
        let kept = Set(ledger.retainedImagePaths.map { URL(fileURLWithPath: $0).lastPathComponent })
        imageQueue.async { [imageDirectory, aside = aside(itemsURL)] in
            let files = (try? FileManager.default.contentsOfDirectory(at: imageDirectory, includingPropertiesForKeys: nil)) ?? []
            let old = (try? Data(contentsOf: aside)) ?? Data()
            for file in files where file.lastPathComponent.hasPrefix(Self.imagePrefix) && !kept.contains(file.lastPathComponent)
                && old.range(of: Data(file.lastPathComponent.utf8)) == nil {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private enum Clip {
        case item(ClipboardItem)
        /// It joins the history once it is stored.
        case picture(Data, isPNG: Bool)
    }

    private func readPasteboard() -> Clip? {
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        // Privacy gate BEFORE reading any content off the pasteboard. While the apps change, either one can
        // have put it there.
        for app in [appInFront, frontApp()] where ClipboardFilter.shouldIgnore(pasteboardTypes: types, sourceBundleID: app?.bundleID) { return nil }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            let name = first.lastPathComponent
            let isDir = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? first.hasDirectoryPath
            return item(.file(name: name, isDirectory: isDir), first.path, preview: name)
        }

        if let copied = pasteboard.pasteboardItems?.first {
            let png = copied.data(forType: .png).flatMap { $0.isEmpty ? nil : $0 }
            if let data = png ?? copied.data(forType: .tiff), !data.isEmpty { return .picture(data, isPNG: png != nil) }
        }

        guard let text = pasteboard.string(forType: .string), text.utf16.count <= ClipboardContent.maximumClipLength,
              text.contains(where: { !$0.isWhitespace }) else { return nil }
        return item(ClipboardClassifier.classify(text: text), text, preview: ClipboardClassifier.makePreview(text))
    }

    private func item(_ kind: ClipboardItemKind, _ text: String, preview: String) -> Clip {
        .item(ClipboardItem(kind: kind, text: text, preview: preview, sourceApp: appInFront?.name,
                            sourceBundleID: appInFront?.bundleID, copiedAt: Date()))
    }

    private func keep(_ clip: Clip) {
        switch clip {
        case .item(let item): send(.captured(item))
        case .picture(let data, let isPNG): keepPicture(data, isPNG: isPNG, from: appInFront)
        }
    }

    private func keepPicture(_ data: Data, isPNG: Bool, from app: SourceApp?) {
        imageQueue.async { [weak self, imageDirectory] in
            guard let stored = Self.store(data, isPNG: isPNG, in: imageDirectory) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else {
                        // The history was turned off meanwhile.
                        try? FileManager.default.removeItem(at: stored.file)
                        return
                    }
                    self.send(.captured(ClipboardItem(
                        kind: .image(pixelWidth: stored.width, pixelHeight: stored.height), text: stored.file.path,
                        preview: "Image \(stored.width)×\(stored.height)", sourceApp: app?.name, sourceBundleID: app?.bundleID,
                        copiedAt: Date(), contentHash: stored.hash)))
                }
            }
        }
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
    nonisolated static func write(_ data: Data, to file: URL) -> Bool {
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
                MainActor.assumeIsolated { self?.appChanged() }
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
            MainActor.assumeIsolated {
                self?.saveAgain()
                self?.refreshNow()
            }
        }
        timer.resume()
        pollTimer = timer
    }

    // MARK: - Persistence (owner-only 0o600 files)

    private var itemsURL: URL { storageDirectory.appendingPathComponent("clipboard-history.json") }
    private var scratchpadURL: URL { storageDirectory.appendingPathComponent("scratchpad.txt") }

    private func loadItems() -> [ClipboardItem] {
        load(itemsURL) { try JSONDecoder().decode([ClipboardItem].self, from: $0) }?
            .filter { $0.cachedImagePath.map(FileManager.default.fileExists(atPath:)) ?? true } ?? []
    }

    private func loadScratchpad() -> String {
        load(scratchpadURL) { String(data: $0, encoding: .utf8) } ?? ""
    }

    private func load<Value>(_ file: URL, _ read: (Data) throws -> Value?) -> Value? {
        guard unsaved[file] != nil || FileManager.default.fileExists(atPath: file.path) else { return nil }
        if let data = unsaved[file] ?? (try? Data(contentsOf: file)), let value = try? read(data) { return value }
        unreadable.insert(file)
        return nil
    }

    /// Where a file that cannot be read goes: "clipboard-history.unreadable.json".
    private func aside(_ file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("unreadable").appendingPathExtension(file.pathExtension)
    }

    private func save(_ data: Data, to file: URL) {
        if unreadable.contains(file) {
            // Moves it over one that was put aside before.
            guard rename(file.path, aside(file).path) == 0 || errno == ENOENT else {
                unsaved[file] = data
                return
            }
            unreadable.remove(file)
        }
        unsaved[file] = Self.write(data, to: file) ? nil : data
    }

    private func saveAgain() {
        guard !unsaved.isEmpty else { return }
        for (file, data) in unsaved { save(data, to: file) }
        if unsaved.isEmpty { send(.saved(true)) }
    }
}
