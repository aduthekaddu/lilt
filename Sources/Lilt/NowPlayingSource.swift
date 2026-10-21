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
    private var presence = NowPlayingPresence()
    private var deadlineWork: DispatchWorkItem?
    private var restartDelay: TimeInterval = 1
    private var launchedAt = Date()
    private var staleWork: DispatchWorkItem?
    private var stopped = false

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
        process?.terminate()
        process = nil
        endActivity()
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
            launchedAt = Date()
        } catch {
            scheduleRestart()
        }
    }

    private func bridgeExited() {
        process = nil
        input = nil
        buffer.removeAll()
        guard !stopped else { return }
        // Only a helper that ran for a while earns a fast restart; one that keeps dying backs off.
        if Date().timeIntervalSince(launchedAt) > 30 { restartDelay = 1 }
        // If no restarted helper confirms the player within a few seconds, stop showing it. The
        // first death sets the deadline; later deaths must not push it back.
        if staleWork == nil {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.staleWork = nil
                    guard self.current != nil else { return }
                    self.endActivity()
                }
            }
            staleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        }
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
            break
        case "empty":
            // Players report no item for a moment between tracks; only a lasting gap ends the activity.
            confirmPlayerState()
            presence.receivedEmpty(at: Date())
            scheduleDeadline()
        case "state":
            apply(message)
        default:
            break
        }
    }

    /// A helper reported the player, so the deadline set by a helper's death no longer applies.
    private func confirmPlayerState() {
        staleWork?.cancel()
        staleWork = nil
    }

    /// Keeps one timer armed for the presence deadline, if there is one.
    private func scheduleDeadline() {
        deadlineWork?.cancel()
        deadlineWork = nil
        guard let deadline = presence.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadlineWork = nil
                // Dispatch and wall clocks can disagree slightly; if it fired early, wait out the rest.
                if self.presence.tick(at: Date()) { self.endActivity() } else { self.scheduleDeadline() }
            }
        }
        deadlineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: work)
    }

    private func endActivity() {
        deadlineWork?.cancel()
        deadlineWork = nil
        presence.reset()
        if current != nil { host?.end(Self.activityID) }
        current = nil
    }

    private func apply(_ message: [String: Any]) {
        guard let title = message["title"] as? String, !title.isEmpty else { return }
        confirmPlayerState()
        if let id = message["artworkId"] as? String, let encoded = message["artwork"] as? String,
           let data = Data(base64Encoded: encoded), let image = NSImage(data: data) {
            artwork.store(image, for: id)
        }
        let playing = message["playing"] as? Bool ?? false
        // Players report odd numbers (live streams, broken metadata). Keep only sane, finite values.
        func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
            guard let value = message[key] as? Double, value.isFinite, range.contains(value) else { return nil }
            return value
        }
        let now = Date().timeIntervalSince1970
        let duration = number("duration", in: 0.5...(7 * 86_400))
        let elapsed = min(number("elapsed", in: 0...(7 * 86_400)) ?? 0, duration ?? .greatestFiniteMagnitude)
        let content = NowPlayingContent(
            title: String(title.prefix(300)),
            artist: String((message["artist"] as? String ?? "").prefix(300)),
            album: String((message["album"] as? String ?? "").prefix(300)),
            sourceBundleID: message["bundle"] as? String,
            isPlaying: playing,
            duration: duration,
            elapsed: elapsed,
            elapsedAnchor: Date(timeIntervalSince1970: number("timestamp", in: (now - 7 * 86_400)...(now + 60)) ?? now),
            rate: number("rate", in: 0...16) ?? (playing ? 1 : 0),
            artworkID: message["artworkId"] as? String)

        // Peek when something new starts, not when the same track pauses or seeks.
        let isNewItem = current.map { content.isDifferentTrack(from: $0) } ?? true
        let resumed = current.map { !$0.isPlaying && playing } ?? false
        current = content
        presence.received(playing: playing, at: Date())
        scheduleDeadline()
        let activity = Activity(id: Self.activityID, source: "nowplaying", priority: playing ? .active : .ambient,
                                content: .nowPlaying(content), startedAt: Date())
        host?.upsert(activity, alert: (isNewItem && playing) || (resumed && host?.activity(Self.activityID) == nil))
    }
}
