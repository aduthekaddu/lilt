import AppKit
import LiltCore

/// Feeds the system's Now Playing state into the island through LiltMediaBridge, a helper
/// whose `com.apple.` bundle ID lets it read MediaRemote. The helper writes JSON lines;
/// this source decodes them, lets `NowPlayingSession` decide, and carries out its actions.
@MainActor
final class NowPlayingSource: ActivitySource {
    static let activityID: ActivityID = "nowplaying"

    private let artwork: ArtworkProvider
    /// The words of what plays. Nil in a test without them.
    let lyrics: LyricsSource?
    private var host: ActivityHost?
    private var session = NowPlayingSession()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    /// Identifies the live helper. Lines and exits from a helper that was replaced or stopped are ignored.
    private var generation: UInt64 = 0
    /// Each timer remembers its serial, so a block that was replaced does nothing if it still runs.
    private var timers: [NowPlayingSession.Deadline: (serial: UInt64, work: DispatchWorkItem)] = [:]
    private var timerSerial: UInt64 = 0
    /// The name of a running app, for a track whose player gives it no words. Tests replace it.
    var appName: (_ bundleID: String) -> String? = {
        NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName
    }
    /// Whether an app is still heard while its track is paused. Tests replace it.
    var playsSound: (_ bundleID: String) -> Bool = AudioDevices.helperPlays
    /// A new track peeks with its cover (a setting). Off, the wings still update.
    var peeksOnTrackChange = true
    /// Which apps to leave out, and how long a paused track stays (settings).
    var rules: NowPlayingRules {
        get { session.rules }
        set {
            guard newValue != session.rules else { return }
            let shown = session.current
            handle(.rules(newValue))
            // The track of an app that was taken back. Its cover came while nobody wanted it.
            if shown == nil, let current = session.current { artwork.want(current.artworkID, holdPrevious: false) }
        }
    }
    /// A change of track or helper reaches the tune even when the island hides the player.
    var onReport: (NowPlayingSession.Report) -> Void = { _ in }
    /// The app whose track is on the island.
    var player: (bundleID: String, name: String)? {
        session.current?.sourceBundleID.flatMap { id in appName(id).map { (id, $0) } }
    }
    /// The process id of the helper whose report is on screen. The debug interface shows it, so
    /// a drive can tell a restarted helper's report from the one its dead predecessor left.
    private(set) var reportingHelper: pid_t?
    /// How the helper is, for Settings.
    let status = MediaBridgeStatus()
    /// Called once the helper has answered, or it is clear that it will not, or it has had its time.
    private var answered: [(check: UInt64, done: () -> Void)] = []
    private var checks: UInt64 = 0
    /// The program that reads what plays. Tests give their own.
    private let helper: URL

    init(artwork: ArtworkProvider, lyrics: LyricsSource? = nil, helper: URL = NowPlayingSource.bundledHelper) {
        self.artwork = artwork
        self.lyrics = lyrics
        self.helper = helper
        lyrics?.onChange = { [weak self] _ in self?.showCurrent() }
        status.restart = { [weak self] in self?.handle(.restart) }
        status.check = { [weak self] in self?.check {} }
    }

    func start(_ host: ActivityHost) {
        self.host = host
        handle(.start)
    }

    func stop() {
        let process = self.process
        retireHelper()
        process?.terminate()
        handle(.stop)
    }

    /// Asks the helper to read the player again. News during a sleep can have been lost.
    func refresh() { ask(["cmd": "refresh"]) }

    /// Finds out whether the helper still answers. One that does not is replaced.
    func check(_ done: @escaping () -> Void) {
        checks += 1
        let check = checks
        answered.append((check, done))
        ask(nil)
        // A new helper may take longer for its first answer than whoever asks here waits.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkWithin) { [weak self] in
            MainActor.assumeIsolated { self?.tell { $0 == check } }
        }
    }

    /// A little more than a helper that works has for its answer, so that the verdict on one that hangs comes first.
    static let checkWithin = NowPlayingSession.answerWithin + 0.25

    private func tell(_ isMeant: (UInt64) -> Bool) {
        let told = answered.filter { isMeant($0.check) }
        answered.removeAll { isMeant($0.check) }
        told.forEach { $0.done() }
    }

    func send(_ command: MediaCommand) {
        let object: [String: Any]
        switch command {
        case .play: object = ["cmd": "play"]
        case .pause: object = ["cmd": "pause"]
        case .togglePlayPause: object = ["cmd": "toggle"]
        case .next: object = ["cmd": "next"]
        case .previous: object = ["cmd": "previous"]
        case .seek(let position): object = ["cmd": "seek", "position": position]
        }
        ask(object)
    }

    /// Sends `object`, and has the helper say that it took it. Nothing is asked while nobody needs it, so an
    /// idle helper sleeps.
    private func ask(_ object: [String: Any]?) {
        object.map(write)
        write(["cmd": "ping"])
        handle(.asked)
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        // The throwing API reports a dead helper as an error instead of raising an exception.
        do {
            try input?.write(contentsOf: data + Data([0x0A]))
        } catch {
            input = nil
        }
    }

    // MARK: - Session actions

    private func handle(_ input: NowPlayingSession.Input, at now: Date = Date()) {
        let before = session.report
        let actions = session.handle(input, at: now)
        if before != session.report { onReport(session.report) }
        defer {
            if status.health != session.health { status.health = session.health }
            if session.deadlines[.answer] == nil { tell { _ in true } }
        }
        for action in actions {
            switch action {
            case .show(let content, let peek):
                lyrics?.handle(.track(LyricsQuery(content)))
                show(content, alert: (peek == .always && peeksOnTrackChange) || (peek == .ifAbsent && host?.activity(Self.activityID) == nil))
            case .end:
                host?.end(Self.activityID)
            case .schedule(let deadline, let date):
                schedule(deadline, at: date)
            case .cancel(let deadline):
                timers.removeValue(forKey: deadline)?.work.cancel()
            case .launchHelper:
                launch()
            case .stopHelper:
                endHelper()
            case .endArtworkHold:
                artwork.endHold()
            }
        }
    }

    private func show(_ content: NowPlayingContent, alert: Bool) {
        var content = content
        if let lyrics { content.lyrics = lyrics.drawer }
        host?.upsert(Activity(id: Self.activityID, source: "nowplaying", priority: content.isPlaying ? .active : .ambient,
                              content: .nowPlaying(content), startedAt: Date()), alert: alert)
    }

    /// The drawer has changed, and the track has not.
    private func showCurrent() {
        if let current = session.current { show(current, alert: false) }
    }

    private func schedule(_ deadline: NowPlayingSession.Deadline, at date: Date) {
        timers[deadline]?.work.cancel()
        timerSerial &+= 1
        let serial = timerSerial
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timers[deadline]?.serial == serial else { return }
                self.timerFired(deadline, at: Date())
            }
        }
        timers[deadline] = (serial, work)
        // The session's deadlines are dates it checks against the clock, so time asleep counts.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), execute: work)
    }

    /// The timer set for `deadline` went off at `now`; the session decides what that means (it
    /// may be early). Does nothing if no timer is set for it.
    func timerFired(_ deadline: NowPlayingSession.Deadline, at now: Date) {
        guard session.isRunning, let timer = timers.removeValue(forKey: deadline) else { return }
        timer.work.cancel()
        handle(.timerFired(deadline, playerSounds: deadline == .presence && session.current?.sourceBundleID.map(playsSound) == true), at: now)
    }

    // MARK: - Helper process

    nonisolated static var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LiltMediaBridge.app/Contents/MacOS/LiltMediaBridge")
    }

    private func launch() {
        guard session.isRunning else { return }
        endHelper()
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            return handle(.helperMissing)
        }
        let generation = self.generation
        let process = Process()
        process.executableURL = helper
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
                // The end of what it says is the end of the helper. News of the process itself can overtake its
                // last line, which may be the reason why it ended.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.bridgeEnded(generation) } }
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(data, from: generation) } }
        }
        do {
            try process.run()
            self.process = process
            input = stdin.fileHandleForWriting
            output = stdout.fileHandleForReading
            handle(.launched)
            // One that starts and then says nothing would otherwise never be noticed.
            ask(nil)
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            retireHelper()
            handle(.launchFailed)
        }
    }

    /// Ends the current helper, whatever it is doing. It keeps nothing that could be lost.
    private func endHelper() {
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        retireHelper()
    }

    /// Forgets the current helper, so anything it already queued is dropped.
    private func retireHelper() {
        generation &+= 1
        output?.readabilityHandler = nil
        output = nil
        input = nil
        process = nil
        buffer.removeAll()
    }

    private func bridgeEnded(_ generation: UInt64) {
        guard generation == self.generation, session.isRunning else { return }
        endHelper()
        handle(.helperDied)
    }

    private func consume(_ data: Data, from generation: UInt64) {
        guard generation == self.generation, session.isRunning else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            receive(line, at: Date())
        }
        if buffer.count > 4_000_000 { buffer.removeAll() }
    }

    /// One line from the helper, received at `now`.
    func receive(_ line: Data, at now: Date) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = message["type"] as? String else { return }
        let word: NowPlayingSession.Input = switch type {
        case "error": .helperRefused
        case "pong": .helperAnswered
        default: .helperSpoke
        }
        handle(word, at: now)
        switch type {
        case "empty":
            handle(.empty, at: now)
        case "state":
            if let content = content(from: message, at: now) {
                reportingHelper = process?.processIdentifier
                handle(.state(content), at: now)
            } else {
                handle(.empty, at: now)
            }
        default:
            break
        }
    }

    /// Decodes a state message, storing its artwork on the way. Nil when nothing names the track.
    private func content(from message: [String: Any], at date: Date) -> NowPlayingContent? {
        func text(_ key: String) -> String { message[key] as? String ?? "" }
        let bundle = message["bundle"] as? String
        // First, and also for a track nothing names yet: the bridge sends each cover only once.
        if let id = message["artworkId"] as? String, let encoded = message["artwork"] as? String,
           let data = Data(base64Encoded: encoded), let image = NSImage(data: data) {
            artwork.store(image, for: id)
        }
        guard let names = TrackNames(title: text("title"), artist: text("artist"), album: text("album"),
                                     app: { bundle.flatMap(appName) }) else { return nil }
        let playing = message["playing"] as? Bool ?? false
        // Players report odd numbers (live streams, broken metadata). Keep only sane, finite values.
        func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
            guard let value = message[key] as? Double, value.isFinite, range.contains(value) else { return nil }
            return value
        }
        let now = date.timeIntervalSince1970
        let duration = number("duration", in: 0.5...(7 * 86_400))
        let elapsed = min(number("elapsed", in: 0...(7 * 86_400)) ?? 0, duration ?? .greatestFiniteMagnitude)
        let content = NowPlayingContent(
            title: String(names.title.prefix(300)),
            artist: String(names.artist.prefix(300)),
            album: String(names.album.prefix(300)),
            sourceBundleID: bundle,
            isPlaying: playing,
            duration: duration,
            elapsed: elapsed,
            elapsedAnchor: Date(timeIntervalSince1970: number("timestamp", in: (now - 7 * 86_400)...(now + 60)) ?? now),
            rate: number("rate", in: 0...16) ?? (playing ? 1 : 0),
            artworkID: message["artworkId"] as? String)
        if !rules.ignores(content) { artwork.want(content.artworkID, holdPrevious: session.holdsPreviousArtwork(for: content)) }
        return content
    }
}

/// The helper's health as Settings shows it.
@MainActor @Observable
final class MediaBridgeStatus {
    fileprivate(set) var health = MediaBridgeHealth.starting
    @ObservationIgnored fileprivate(set) var restart: () -> Void = {}
    /// Asks the helper whether it is still there.
    @ObservationIgnored fileprivate(set) var check: () -> Void = {}

    init(health: MediaBridgeHealth = .starting) { self.health = health }
}
