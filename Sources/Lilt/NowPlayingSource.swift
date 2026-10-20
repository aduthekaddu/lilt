import AppKit
import LiltCore

/// Feeds the system's Now Playing state into the island through LiltMediaBridge, a helper
/// whose `com.apple.` bundle ID lets it read MediaRemote. The helper writes JSON lines;
/// this source turns them into the `nowplaying` activity and sends transport commands back.
@MainActor
final class NowPlayingSource: ActivitySource {
    static let activityID: ActivityID = "nowplaying"

    private let artwork: ArtworkProvider
    private var host: ActivityHost?
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var current: NowPlayingContent?
    private var idleWork: DispatchWorkItem?
    private var restartDelay: TimeInterval = 1
    private var stopped = false
    /// How long a paused player keeps its spot before the island lets it go.
    var pausedLinger: TimeInterval = 20

    init(artwork: ArtworkProvider) {
        self.artwork = artwork
    }

    func start(_ host: ActivityHost) {
        self.host = host
        stopped = false
        launch()
    }

    func stop() {
        stopped = true
        idleWork?.cancel()
        process?.terminate()
        process = nil
        if current != nil { host?.end(Self.activityID) }
        current = nil
    }

    func send(_ command: MediaCommand) {
        let object: [String: Any]
        switch command {
        case .togglePlayPause: object = ["cmd": "toggle"]
        case .next: object = ["cmd": "next"]
        case .previous: object = ["cmd": "previous"]
        case .seek(let position): object = ["cmd": "seek", "position": position]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        // The throwing API reports a dead helper as an error instead of raising an exception.
        do {
            try input?.write(contentsOf: data + Data([0x0A]))
        } catch {
            input = nil
        }
    }

    // MARK: - Helper process

    private var bridgeURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LiltMediaBridge.app/Contents/MacOS/LiltMediaBridge")
    }

    private func launch() {
        guard !stopped, FileManager.default.isExecutableFile(atPath: bridgeURL.path) else { return }
        let process = Process()
        process.executableURL = bridgeURL
        let stdout = Pipe()
        let stdin = Pipe()
        process.standardOutput = stdout
        process.standardInput = stdin
        process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // At EOF the handler keeps firing with empty data; detach it or it spins.
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(data) } }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.bridgeExited() } }
        }
        do {
            try process.run()
            self.process = process
            input = stdin.fileHandleForWriting
        } catch {
            scheduleRestart()
        }
    }

    private func bridgeExited() {
        process = nil
        input = nil
        buffer.removeAll()
        guard !stopped else { return }
        scheduleRestart()
    }

    /// Restarts with backoff, so a helper that cannot run never becomes a busy loop.
    private func scheduleRestart() {
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.launch() }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(line)
        }
        if buffer.count > 4_000_000 { buffer.removeAll() }
    }

    private func handle(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = message["type"] as? String else { return }
        switch type {
        case "hello":
            restartDelay = 1
        case "empty":
            idleWork?.cancel()
            if current != nil { host?.end(Self.activityID) }
            current = nil
        case "state":
            apply(message)
        default:
            break
        }
    }

    private func apply(_ message: [String: Any]) {
        guard let title = message["title"] as? String, !title.isEmpty else { return }
        if let id = message["artworkId"] as? String, let encoded = message["artwork"] as? String,
           let data = Data(base64Encoded: encoded), let image = NSImage(data: data) {
            artwork.store(image, for: id)
        }
        let playing = message["playing"] as? Bool ?? false
        let content = NowPlayingContent(
            title: title,
            artist: message["artist"] as? String ?? "",
            album: message["album"] as? String ?? "",
            sourceBundleID: message["bundle"] as? String,
            isPlaying: playing,
            duration: message["duration"] as? Double,
            elapsed: message["elapsed"] as? Double ?? 0,
            elapsedAnchor: Date(timeIntervalSince1970: message["timestamp"] as? Double ?? Date().timeIntervalSince1970),
            rate: message["rate"] as? Double ?? (playing ? 1 : 0),
            artworkID: message["artworkId"] as? String)

        // Peek when something new starts, not when the same track pauses or seeks.
        let isNewItem = current.map { content.isDifferentTrack(from: $0) } ?? true
        let resumed = current.map { !$0.isPlaying && playing } ?? false
        current = content
        idleWork?.cancel()
        if !playing {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.current?.isPlaying == false else { return }
                    self.host?.end(Self.activityID)
                    self.current = nil
                }
            }
            idleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + pausedLinger, execute: work)
        }
        let activity = Activity(id: Self.activityID, source: "nowplaying", priority: playing ? .active : .ambient,
                                content: .nowPlaying(content), startedAt: Date())
        host?.upsert(activity, alert: (isNewItem && playing) || (resumed && host?.activity(Self.activityID) == nil))
    }
}
