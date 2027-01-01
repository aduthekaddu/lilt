import AppKit
import AVFoundation
import MediaPlayer

/// A deterministic Now Playing source for driving notch apps in tests.
/// It synthesizes a quiet melody (so audio visualizers have signal), publishes
/// MPNowPlayingInfoCenter metadata with generated artwork, and obeys remote commands
/// plus `dev.lilt.testplayer.command` distributed notifications
/// (play, pause, next, previous, seek:<seconds>, quit).
/// `--gap <seconds>` clears the now-playing info for that long on every track change, the way
/// real players briefly report nothing between tracks. `--log <file>` appends every printed line.
/// `--live` reports every track with an endless duration, the way live streams do.
/// `--omit title,artist,album` leaves those words out of every track, the way some radios do.
/// A notification whose userInfo names another process in "pid" is ignored.
final class TestPlayer: NSObject, NSApplicationDelegate {
    struct Track {
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let colors: (NSColor, NSColor)
        let baseHz: Double
    }

    let tracks = [
        Track(title: "Spring Constant", artist: "The Dampers", album: "Critically Damped", duration: 214,
              colors: (NSColor(red: 0.42, green: 0.0, blue: 1.0, alpha: 1), NSColor(red: 1.0, green: 0.24, blue: 0.47, alpha: 1)), baseHz: 220),
        Track(title: "Interruptible Transitions (Extended Mix)", artist: "Velocity Preserved", album: "Retargeting", duration: 187,
              colors: (NSColor(red: 0.0, green: 0.62, blue: 0.55, alpha: 1), NSColor(red: 0.98, green: 0.82, blue: 0.2, alpha: 1)), baseHz: 262),
        Track(title: "Notch", artist: "Lilt", album: "A little motion", duration: 240,
              colors: (NSColor(red: 0.95, green: 0.35, blue: 0.1, alpha: 1), NSColor(red: 0.2, green: 0.1, blue: 0.5, alpha: 1)), baseHz: 196),
    ]

    var index = 0
    var playing = false
    var elapsedAtAnchor: Double = 0
    var anchor = Date()
    var gap: Double = 0
    var live = false
    var omitted: Set<String> = []
    var skipGeneration = 0
    var log: URL?
    let engine = AVAudioEngine()
    var phase: Double = 0
    var sampleTime: Double = 0
    var volume: Float = 0.05

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--track"), i + 1 < args.count, let n = Int(args[i + 1]) {
            // Swift's % keeps the sign of the dividend, so wrap negative values into range too.
            index = ((n % tracks.count) + tracks.count) % tracks.count
        }
        if args.contains("--silent") { volume = 0 }
        if let i = args.firstIndex(of: "--gap"), i + 1 < args.count, let g = Double(args[i + 1]), g > 0, g < 5 { gap = g }
        live = args.contains("--live")
        if let i = args.firstIndex(of: "--omit"), i + 1 < args.count { omitted = Set(args[i + 1].split(separator: ",").map(String.init)) }
        if let i = args.firstIndex(of: "--log"), i + 1 < args.count { log = URL(fileURLWithPath: args[i + 1]) }
        setUpAudio()
        setUpRemoteCommands()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)),
                                                            name: Notification.Name("dev.lilt.testplayer.command"), object: nil)
        play()
    }

    func setUpAudio() {
        let format = engine.outputNode.inputFormat(forBus: 0)
        let rate = format.sampleRate
        let source = AVAudioSourceNode { [unowned self] _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let track = self.tracks[self.index]
            for frame in 0..<Int(frameCount) {
                var value: Float = 0
                if self.playing {
                    let t = self.sampleTime / rate
                    let step = Int(t * 2) % 4
                    let hz = track.baseHz * [1.0, 1.25, 1.5, 2.0][step]
                    self.phase += 2 * .pi * hz / rate
                    let envelope = 0.55 + 0.45 * sin(2 * .pi * 2 * t)
                    value = Float(sin(self.phase) * envelope) * self.volume
                    self.sampleTime += 1
                }
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = value
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: format.channelCount))
        try? engine.start()
    }

    func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [unowned self] _ in self.play(); return .success }
        center.pauseCommand.addTarget { [unowned self] _ in self.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [unowned self] _ in self.playing ? self.pause() : self.play(); return .success }
        center.nextTrackCommand.addTarget { [unowned self] _ in self.skip(1); return .success }
        center.previousTrackCommand.addTarget { [unowned self] _ in self.skip(-1); return .success }
        center.changePlaybackPositionCommand.addTarget { [unowned self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent, self.seek(to: e.positionTime) else { return .commandFailed }
            return .success
        }
    }

    /// Moves the playhead to `position`, clamped to the track, and publishes. False when `position` is not a time.
    @discardableResult
    func seek(to position: Double) -> Bool {
        guard position.isFinite, position >= 0 else { return false }
        elapsedAtAnchor = min(position, tracks[index].duration)
        anchor = Date()
        publish()
        return true
    }

    var elapsed: Double {
        playing ? elapsedAtAnchor + Date().timeIntervalSince(anchor) : elapsedAtAnchor
    }

    func play() {
        guard !playing else { return }
        anchor = Date()
        playing = true
        publish()
    }

    func pause() {
        guard playing else { return }
        elapsedAtAnchor = elapsed
        playing = false
        publish()
    }

    func skip(_ delta: Int) {
        index = (index + delta + tracks.count) % tracks.count
        elapsedAtAnchor = 0
        anchor = Date()
        guard gap > 0 else { return publish() }
        // Only the latest skip publishes, so quick skips each get the full gap.
        skipGeneration += 1
        let generation = skipGeneration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        say("now playing: nothing for \(gap)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { [self] in
            guard generation == skipGeneration else { return }
            anchor = Date()
            publish()
        }
    }

    /// Prints a line and, with `--log`, appends it to the log file.
    func say(_ line: String) {
        print(line)
        fflush(stdout)
        guard let log else { return }
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
    }

    /// The same rule as `CommandAddress` in LiltCore (this fixture builds on its own): a
    /// positive whole number that fits pid_t, as a number or a string; anything else names nobody.
    static func processID(_ value: Any) -> Int32? {
        switch value {
        case let text as String:
            guard let pid = Int32(text.trimmingCharacters(in: .whitespaces)), pid > 0 else { return nil }
            return pid
        case let number as NSNumber:
            let pid = number.int64Value
            return Double(pid) == number.doubleValue && pid > 0 && pid <= Int64(Int32.max) ? Int32(pid) : nil
        default:
            return nil
        }
    }

    @objc func command(_ note: Notification) {
        // A command naming another process (`lilt-probe notify --pid`) is not for this player.
        if let target = note.userInfo?["pid"] {
            guard Self.processID(target) == ProcessInfo.processInfo.processIdentifier else { return }
        }
        guard let command = note.object as? String else { return }
        if command.hasPrefix("seek:") {
            let number = command.dropFirst("seek:".count).trimmingCharacters(in: .whitespaces)
            guard let position = Double(number) else { return }
            seek(to: position)
            return
        }
        switch command {
        case "play": play()
        case "pause": pause()
        case "next": skip(1)
        case "previous": skip(-1)
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }

    func artwork(for track: Track) -> NSImage {
        let size = NSSize(width: 600, height: 600)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(starting: track.colors.0, ending: track.colors.1)?.draw(in: NSRect(origin: .zero, size: size), angle: -45)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 96, weight: .heavy), .foregroundColor: NSColor.white.withAlphaComponent(0.9), .paragraphStyle: style]
        String(track.artist.prefix(1) + track.title.prefix(1)).draw(in: NSRect(x: 0, y: 230, width: 600, height: 140), withAttributes: attributes)
        image.unlockFocus()
        return image
    }

    func publish() {
        let track = tracks[index]
        let art = artwork(for: track)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: live ? .infinity : track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: art.size) { _ in art },
        ]
        for (word, key) in ["title": MPMediaItemPropertyTitle, "artist": MPMediaItemPropertyArtist, "album": MPMediaItemPropertyAlbumTitle]
        where omitted.contains(word) { info[key] = nil }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
        say("now playing: \(track.title) playing=\(playing) elapsed=\(Int(elapsed))")
    }
}

let app = NSApplication.shared
let delegate = TestPlayer()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
