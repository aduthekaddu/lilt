import CryptoKit
import Foundation
import ImageIO
import LiltCore
import UniformTypeIdentifiers

// LiltMediaBridge streams the system's Now Playing state to Lilt as JSON lines on stdout
// and accepts transport commands as JSON lines on stdin. It must run with a bundle ID that
// starts with `com.apple.`, because MediaRemote answers no one else (verified on macOS 27).
// It is event-driven: it wakes on MediaRemote notifications only, and it stays silent for
// routine position updates that match the extrapolated playhead.

setvbuf(stdout, nil, _IOLBF, 0)

private typealias RegisterFn = @convention(c) (DispatchQueue) -> Void
private typealias InfoFn = @convention(c) (DispatchQueue, @escaping @convention(block) (NSDictionary?) -> Void) -> Void
private typealias PlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
private typealias ClientFn = @convention(c) (DispatchQueue, @escaping @convention(block) (AnyObject?) -> Void) -> Void
private typealias ClientBundleFn = @convention(c) (AnyObject) -> Unmanaged<CFString>?
private typealias CommandFn = @convention(c) (UInt32, NSDictionary?) -> Bool
private typealias ElapsedFn = @convention(c) (Double) -> Void

private struct MediaRemote {
    let register: RegisterFn
    let info: InfoFn
    let playing: PlayingFn
    let client: ClientFn?
    let clientBundle: ClientBundleFn?
    let parentBundle: ClientBundleFn?
    let command: CommandFn
    let setElapsed: ElapsedFn?

    static func load() -> MediaRemote? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let register = symbol("MRMediaRemoteRegisterForNowPlayingNotifications", RegisterFn.self),
              let info = symbol("MRMediaRemoteGetNowPlayingInfo", InfoFn.self),
              let playing = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying", PlayingFn.self),
              let command = symbol("MRMediaRemoteSendCommand", CommandFn.self) else { return nil }
        return MediaRemote(register: register, info: info, playing: playing,
                           client: symbol("MRMediaRemoteGetNowPlayingClient", ClientFn.self),
                           clientBundle: symbol("MRNowPlayingClientGetBundleIdentifier", ClientBundleFn.self),
                           parentBundle: symbol("MRNowPlayingClientGetParentAppBundleIdentifier", ClientBundleFn.self),
                           command: command,
                           setElapsed: symbol("MRMediaRemoteSetElapsedTime", ElapsedFn.self))
    }
}

/// Keys of the Now Playing info dictionary, all sharing MediaRemote's prefix.
private enum InfoKey {
    private static let prefix = "kMRMediaRemote" + "NowPlayingInfo"
    static let album = prefix + "Album"
    static let artist = prefix + "Artist"
    static let artworkData = prefix + "ArtworkData"
    static let didChangeNotification = prefix + "DidChangeNotification"
    static let duration = prefix + "Duration"
    static let elapsedTime = prefix + "ElapsedTime"
    static let playbackRate = prefix + "PlaybackRate"
    static let timestamp = prefix + "Timestamp"
    static let title = prefix + "Title"
}

private final class Bridge {
    private let remote: MediaRemote
    private let queue = DispatchQueue(label: "dev.lilt.media-bridge")
    private var pending: DispatchWorkItem?
    private var last: PlayerReport?
    /// Which playhead samples are worth publishing, including a seek this process sent.
    private var playhead = PlayheadWatch()
    private var lastWasEmpty = false
    /// Whether a player that gives no words has an item.
    private var unnamed = UnnamedItem()
    private var sentArtworkID: String?
    private var artworkCache: (source: Data, id: String, encoded: String)?
    /// Retries left while a new track waits for its artwork, so the island never flashes a placeholder.
    private var artworkWaits = 0

    init(remote: MediaRemote) {
        self.remote = remote
    }

    func start() {
        // Queued before anything can report, so it is the first line.
        queue.async { [self] in emit(.hello) }
        remote.register(queue)
        let names = [
            InfoKey.didChangeNotification,
            "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            "kMRMediaRemoteNowPlayingApplicationClientStateDidChange",
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] _ in
                self?.scheduleRefresh()
            }
        }
        scheduleRefresh()
    }

    /// Coalesces bursts of notifications (a track change sends several) into one read.
    func scheduleRefresh() {
        queue.async { [self] in
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refresh() }
            pending = work
            queue.asyncAfter(deadline: .now() + 0.01, execute: work)
        }
    }

    private func refresh() {
        remote.info(queue) { [weak self] info in
            guard let self else { return }
            self.remote.playing(self.queue) { isPlaying in
                if let client = self.remote.client {
                    client(self.queue) { clientObject in
                        var bundle: String?
                        if let clientObject {
                            bundle = self.remote.parentBundle?(clientObject)?.takeUnretainedValue() as String?
                            if bundle?.isEmpty != false {
                                bundle = self.remote.clientBundle?(clientObject)?.takeUnretainedValue() as String?
                            }
                        }
                        self.publish(info: info, playing: isPlaying, bundle: bundle)
                    }
                } else {
                    self.publish(info: info, playing: isPlaying, bundle: nil)
                }
            }
        }
    }

    private func publish(info: NSDictionary?, playing: Bool, bundle: String?) {
        let info = info ?? [:]
        let title = info[InfoKey.title] as? String ?? ""
        let artist = info[InfoKey.artist] as? String ?? ""
        let album = info[InfoKey.album] as? String ?? ""
        // Lilt finds the app's name; here it is enough that there is an app.
        let finding = unnamed.reported(isNamed: TrackNames(title: title, artist: artist, album: album, app: { nil }) != nil,
                                       app: info.count > 0 ? bundle : nil, playing: playing, at: ProcessInfo.processInfo.systemUptime)
        if case .nothing(let lookAgainIn) = finding {
            if !lastWasEmpty {
                lastWasEmpty = true
                last = nil
                emit(.empty)
            }
            if let lookAgainIn {
                queue.asyncAfter(deadline: .now() + lookAgainIn) { [weak self] in self?.refresh() }
            }
            return
        }
        lastWasEmpty = false
        var artworkID: String?
        var encodedArtwork: String?
        if let data = info[InfoKey.artworkData] as? Data, !data.isEmpty {
            if let cache = artworkCache, cache.source == data {
                artworkID = cache.id
                encodedArtwork = cache.encoded
            } else if let encoded = Self.thumbnail(data) {
                let id = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
                artworkCache = (data, id, encoded)
                artworkID = id
                encodedArtwork = encoded
            }
        }
        let report = PlayerReport(
            playing: playing, bundle: bundle, title: title, artist: artist, album: album,
            duration: info[InfoKey.duration] as? Double,
            elapsed: info[InfoKey.elapsedTime] as? Double,
            timestamp: (info[InfoKey.timestamp] as? Date)?.timeIntervalSince1970,
            rate: info[InfoKey.playbackRate] as? Double, artworkID: artworkID, now: Date().timeIntervalSince1970)
        let sameItem = last.map { report.sameItem(as: $0) } ?? false
        if playhead.isQuiet(report.sample, sameItem: sameItem) { return }
        let isNewTrack = last.map { $0.title != report.title || $0.artist != report.artist || $0.album != report.album } ?? true
        // MediaRemote publishes the metadata of a new track ~50 ms before its artwork. Hold the
        // update up to 100 ms, checking every 25 ms, so the new track and its cover arrive together.
        if isNewTrack, artworkID == nil, artworkWaits < 4 {
            artworkWaits += 1
            queue.asyncAfter(deadline: .now() + 0.025) { [weak self] in self?.refresh() }
            return
        }
        artworkWaits = 0
        last = report

        let newArtwork = artworkID != nil && artworkID != sentArtworkID ? encodedArtwork : nil
        if newArtwork != nil { sentArtworkID = artworkID }
        emit(.state(report, artwork: newArtwork))
    }

    /// Downscales artwork to 256 px JPEG so a track change costs a few kilobytes on the pipe.
    private static func thumbnail(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (output as Data).base64EncodedString()
    }

    func handle(command line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let command = object["cmd"] as? String else { return }
        switch command {
        case "play": _ = remote.command(0, nil)
        case "pause": _ = remote.command(1, nil)
        case "toggle": _ = remote.command(2, nil)
        case "next": _ = remote.command(4, nil)
        case "previous": _ = remote.command(5, nil)
        case "seek":
            // Record the seek before it is sent. The answer arrives on the same queue, and a
            // sample that merely matches the clock must not be dropped as drift.
            if let position = object["position"] as? Double, position.isFinite, position >= 0 {
                queue.sync {
                    playhead.sentSeek(to: position)
                    remote.setElapsed?(position)
                }
            }
        case "refresh": scheduleRefresh()
        // On the queue that reads the player, so that an answer means that queue moves.
        case "ping": queue.async { [self] in emit(.pong) }
        default: break
        }
    }

    /// Call on `queue` only. Each line is one write, so lines never mix.
    private func emit(_ message: MediaBridgeMessage) {
        do {
            try FileHandle.standardOutput.write(contentsOf: message.line())
        } catch {
            // Nobody reads this process any more. Lilt starts another when it needs one.
            exit(1)
        }
    }
}

guard let remote = MediaRemote.load() else {
    print(#"{"type":"error","message":"MediaRemote is unavailable"}"#)
    exit(1)
}

private let bridge = Bridge(remote: remote)
bridge.start()

// Commands arrive one JSON object per line. EOF means Lilt is gone, so the bridge exits with it.
private let input = FileHandle.standardInput
// A command is well under a hundred bytes.
private var commands = LineSplitter(limit: 64 * 1024)
input.readabilityHandler = { handle in
    let chunk = handle.availableData
    if chunk.isEmpty {
        // A command that Lilt sent as it quit takes a moment to reach the player.
        handle.readabilityHandler = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { exit(0) }
        return
    }
    commands.append(chunk).forEach(bridge.handle)
}

RunLoop.main.run()
