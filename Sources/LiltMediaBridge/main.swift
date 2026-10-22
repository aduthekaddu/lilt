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

private struct Snapshot: Equatable {
    var playing: Bool
    var bundle: String?
    var title: String
    var artist: String
    var album: String
    var duration: Double?
    var elapsed: Double
    var timestamp: Double
    var rate: Double
    var artworkID: String?

    /// Same player and the same item. The playhead is decided separately.
    func sameItem(as other: Snapshot) -> Bool {
        bundle == other.bundle && title == other.title && artist == other.artist
            && album == other.album && duration == other.duration && artworkID == other.artworkID
    }

    var sample: PlayheadSample {
        PlayheadSample(playing: playing, elapsed: elapsed, timestamp: timestamp, rate: rate)
    }
}

private final class Bridge {
    private let remote: MediaRemote
    private let queue = DispatchQueue(label: "dev.lilt.media-bridge")
    private var pending: DispatchWorkItem?
    private var last: Snapshot?
    /// Which playhead samples are worth publishing, including a seek this process sent.
    private var playhead = PlayheadWatch()
    private var lastWasEmpty = false
    private var sentArtworkID: String?
    private var artworkCache: (source: Data, id: String, encoded: String)?
    /// Retries left while a new track waits for its artwork, so the island never flashes a placeholder.
    private var artworkWaits = 0

    init(remote: MediaRemote) {
        self.remote = remote
    }

    func start() {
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
        emit(["type": "hello", "version": 1])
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
        let title = info?[InfoKey.title] as? String ?? ""
        guard let info, !title.isEmpty else {
            if !lastWasEmpty {
                lastWasEmpty = true
                last = nil
                emit(["type": "empty"])
            }
            return
        }
        lastWasEmpty = false
        let timestamp = (info[InfoKey.timestamp] as? Date)?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let rateValue = info[InfoKey.playbackRate] as? Double ?? (playing ? 1 : 0)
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
        let snapshot = Snapshot(
            playing: playing, bundle: bundle, title: title,
            artist: info[InfoKey.artist] as? String ?? "",
            album: info[InfoKey.album] as? String ?? "",
            duration: (info[InfoKey.duration] as? Double).flatMap { $0 > 0 ? $0 : nil },
            elapsed: info[InfoKey.elapsedTime] as? Double ?? 0,
            timestamp: timestamp, rate: playing ? max(rateValue, 0) : 0, artworkID: artworkID)
        let sameItem = last.map { snapshot.sameItem(as: $0) } ?? false
        if playhead.isQuiet(snapshot.sample, sameItem: sameItem) { return }
        let isNewTrack = last.map { $0.title != snapshot.title || $0.artist != snapshot.artist || $0.album != snapshot.album } ?? true
        // MediaRemote publishes the metadata of a new track ~50 ms before its artwork. Hold the
        // update up to 100 ms, checking every 25 ms, so the new track and its cover arrive together.
        if isNewTrack, artworkID == nil, artworkWaits < 4 {
            artworkWaits += 1
            queue.asyncAfter(deadline: .now() + 0.025) { [weak self] in self?.refresh() }
            return
        }
        artworkWaits = 0
        last = snapshot

        var message: [String: Any] = [
            "type": "state", "playing": snapshot.playing, "title": snapshot.title, "artist": snapshot.artist,
            "album": snapshot.album, "elapsed": snapshot.elapsed, "timestamp": snapshot.timestamp, "rate": snapshot.rate,
        ]
        if let bundle = snapshot.bundle { message["bundle"] = bundle }
        if let duration = snapshot.duration { message["duration"] = duration }
        if let artworkID {
            message["artworkId"] = artworkID
            if artworkID != sentArtworkID, let encodedArtwork {
                message["artwork"] = encodedArtwork
                sentArtworkID = artworkID
            }
        }
        emit(message)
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
            // Record the seek before it is sent. The answer can arrive on this queue, and a
            // sample that merely matches the clock must not be dropped as drift.
            if let position = object["position"] as? Double, position.isFinite, position >= 0 {
                queue.async { [self] in self.playhead.sentSeek(to: position) }
                remote.setElapsed?(position)
            }
        case "refresh": scheduleRefresh()
        default: break
        }
    }

    private func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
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
private var pendingInput = Data()
input.readabilityHandler = { handle in
    let chunk = handle.availableData
    if chunk.isEmpty {
        exit(0)
    }
    pendingInput.append(chunk)
    while let newline = pendingInput.firstIndex(of: 0x0A) {
        let line = pendingInput.subdata(in: pendingInput.startIndex..<newline)
        pendingInput.removeSubrange(pendingInput.startIndex...newline)
        bridge.handle(command: line)
    }
}

RunLoop.main.run()
