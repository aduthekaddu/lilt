import AppKit
import Observation
import Testing
@testable import Lilt
import LiltCore

/// Stands in for a SwiftUI view. Each render reads what the view would read, subscribes to what
/// it read (as SwiftUI does), and when told of a change renders again at once, inside the
/// notification. SwiftUI does that when the notification flushes other pending updates: a cover
/// that changed just before, whose `onChange` starts an animation. Which views it renders then
/// depends on the order observers are called in, which differs from process to process; this
/// double always renders, so a view that would read a stale value here always does.
/// This is not SwiftUI. `NowPlayingRenderedPageTests` hosts the real views.
@MainActor
final class EagerRenderer<Shown> {
    private let read: @MainActor () -> Shown
    private(set) var shown: Shown
    private(set) var renders = 0

    init(_ read: @escaping @MainActor () -> Shown) {
        self.read = read
        shown = read()
        render()
    }

    private func render() {
        renders += 1
        shown = withObservationTracking { read() } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.render() }
        }
    }
}

/// What the island's views are given for Now Playing in one presentation: its kind and the track
/// it carries (nil when it shows no Now Playing). `IslandContentView` reads the presentation and
/// hands the open page, the peek and the wings their activity; this is what they get.
struct PageShown: Equatable, CustomStringConvertible {
    var kind: Presentation.Kind
    var track: NowPlayingContent?

    init(_ presentation: Presentation) {
        kind = presentation.kind
        let activity: Activity? = switch presentation {
        case .expanded(_, let activity): activity
        case .peek(let activity): activity
        case .compact(let primary, _): primary
        case .hidden, .dormant, .hud: nil
        }
        if let activity, case .nowPlaying(let content) = activity.content { track = content } else { track = nil }
    }

    var description: String {
        guard let track else { return "\(kind.rawValue): no track" }
        return "\(kind.rawValue): \(track.title) / \(track.artist), \(track.duration.map { "\(Int($0)) s" } ?? "no duration")"
            + ", elapsed \(track.elapsed) at \(track.elapsedAnchor.timeIntervalSince1970), \(track.isPlaying ? "playing" : "paused")"
    }
}

/// What the cover and the bars read from the artwork: the face, whether its image is there, and
/// whether it has a tint.
struct CoverShown: Equatable {
    var face: ArtworkHold.Face
    var hasImage: Bool
    var hasTint: Bool

    @MainActor init(_ artwork: ArtworkProvider) {
        face = artwork.face
        hasImage = artwork.image(face.artworkID) != nil
        hasTint = artwork.tint(of: face) != nil
    }
}

/// A track as the test player publishes it.
struct Track {
    var title: String
    var artist: String
    var album: String
    var duration: Double?
    /// The artwork id the bridge derives from the cover, and the cover as a PNG.
    var artworkID: String?
    var bundle: String? = "dev.lilt.testplayer"

    static let springConstant = Track(title: "Spring Constant", artist: "The Dampers", album: "Critically Damped",
                                      duration: 214, artworkID: "f61354ae5cba3378")
    static let interruptible = Track(title: "Interruptible Transitions (Extended Mix)", artist: "Velocity Preserved",
                                     album: "Retargeting", duration: 187, artworkID: "2e7e59e4586b93dd")
    static let notch = Track(title: "Notch", artist: "Lilt", album: "A little motion", duration: 240, artworkID: "a4fb48bd20454161")
    /// The test player's three tracks, in its order.
    static let player = [springConstant, interruptible, notch]

    func by(_ artist: String) -> Track {
        var track = self
        track.artist = artist
        return track
    }

    func from(_ bundle: String?) -> Track {
        var track = self
        track.bundle = bundle
        return track
    }

    /// A small cover of its own colour, so every track's tint differs.
    var cover: Data? {
        guard let artworkID else { return nil }
        let hash = artworkID.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let color = NSColor(deviceRed: Double(hash % 255) / 255, green: Double((hash >> 8) % 255) / 255,
                            blue: Double((hash >> 16) % 255) / 255, alpha: 1)
        for x in 0..<8 { for y in 0..<8 { rep.setColor(color, atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Writes what LiltMediaBridge writes: a state line per report, with the cover's bytes only when
/// its artwork id differs from the one it sent last, and an empty line when nothing plays.
struct Bridge {
    private var sentArtworkID: String?

    mutating func state(_ track: Track, playing: Bool, elapsed: Double, at time: Date) -> Data {
        var message: [String: Any] = ["type": "state", "playing": playing, "title": track.title, "artist": track.artist,
                                      "album": track.album, "elapsed": elapsed, "timestamp": time.timeIntervalSince1970,
                                      "rate": playing ? 1.0 : 0.0]
        if let bundle = track.bundle { message["bundle"] = bundle }
        if let duration = track.duration { message["duration"] = duration }
        if let id = track.artworkID {
            message["artworkId"] = id
            if id != sentArtworkID, let cover = track.cover {
                message["artwork"] = cover.base64EncodedString()
                sentArtworkID = id
            }
        }
        return try! JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])
    }

    func empty() -> Data { Data(#"{"type":"empty"}"#.utf8) }
}

/// Every motion setting: each preset, with and without Reduce Motion.
let everyMotion: [MotionSystem] = MotionPreset.all.flatMap { preset in
    [false, true].map { MotionSystem(preset: preset, reduceMotion: $0) }
}

extension MotionSystem: CustomTestStringConvertible {
    public var testDescription: String { preset.name + (reduceMotion ? " + Reduce Motion" : "") }
}

/// The island with its real controller, Now Playing source and artwork, fed the lines the bridge
/// writes. `wait` moves `now` and fires the source's presence deadline if one is set. It does not
/// run the controller's dispatch timers, and it does not expire artwork. Those use the wall clock.
/// The page and the cover here are `EagerRenderer`s. They are not SwiftUI views.
@MainActor
final class Island {
    let artwork: ArtworkProvider
    let controller: IslandController
    let source: NowPlayingSource
    private let host: ActivityHost
    private var bridge = Bridge()
    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    /// What the content view gives the Now Playing page, the peek and the wings.
    let page: EagerRenderer<PageShown>
    /// What the cover and the bars draw.
    let cover: EagerRenderer<CoverShown>
    /// The content the last state report describes, built here from what was sent.
    private(set) var reported: NowPlayingContent?

    var state: IslandViewState { controller.state }
    var model: IslandModel { controller.model }

    init(motion: MotionSystem = MotionSystem(), peeks: Bool = true) {
        let artwork = ArtworkProvider()
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                          behavior: IslandBehavior(haptics: false), motion: motion)
        self.artwork = artwork
        self.controller = controller
        host = ActivityHost(controller: controller)
        source = NowPlayingSource(artwork: artwork)
        page = EagerRenderer { PageShown(controller.state.presentation) }
        cover = EagerRenderer { CoverShown(artwork) }
        source.peeksOnTrackChange = peeks
        source.start(host)
    }

    func wait(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        // Presence only. The source ignores a firing that is early or not scheduled.
        // Controller timers and artwork expiry are not on this clock. They use the wall clock.
        source.timerFired(.presence, at: now)
    }

    /// The player reports `track` after `delay`.
    func play(_ track: Track, playing: Bool = true, elapsed: Double = 0, after delay: TimeInterval = 0) {
        wait(delay)
        source.receive(bridge.state(track, playing: playing, elapsed: elapsed, at: now), at: now)
        // The report carries its time as seconds since 1970, as the bridge writes it.
        let stamp = Date(timeIntervalSince1970: now.timeIntervalSince1970)
        reported = NowPlayingContent(title: track.title, artist: track.artist, album: track.album, sourceBundleID: track.bundle,
                                     isPlaying: playing, duration: track.duration,
                                     elapsed: min(elapsed, track.duration ?? .greatestFiniteMagnitude),
                                     elapsedAnchor: stamp, rate: playing ? 1 : 0, artworkID: track.artworkID)
    }

    /// The player reports nothing playing after `delay`, as between tracks.
    func nothing(after delay: TimeInterval = 0) {
        wait(delay)
        source.receive(bridge.empty(), at: now)
    }

    /// Next or Previous on a player that reports nothing for `gap` seconds before the new track.
    func skip(to track: Track, gap: TimeInterval = 0.5, after delay: TimeInterval = 0) {
        if gap > 0 {
            nothing(after: delay)
            play(track, after: gap)
        } else {
            play(track, after: delay)
        }
    }

    func send(_ event: IslandEvent) {
        controller.send(event)
    }

    /// `lilt open`, then the Now Playing page's button.
    func openNowPlaying() {
        send(.command(.expand))
        send(.pointerEntered)
        send(.selectPage(.activity(NowPlayingSource.activityID)))
    }

    /// The Now Playing content the model presents, as the views should be given it.
    var modelShows: PageShown { PageShown(model.presentation) }

    /// What the island draws for Now Playing is what the model holds: the page was given the
    /// model's presentation and the cover draws the artwork's current face.
    func expectUpToDate(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(state.presentation == model.presentation, comment, sourceLocation: sourceLocation)
        #expect(page.shown == modelShows, comment, sourceLocation: sourceLocation)
        #expect(cover.shown == CoverShown(artwork), comment, sourceLocation: sourceLocation)
    }

    /// The page shows `track` as last reported, in a presentation of `kind`, with its cover.
    func expectShowsLastReport(in kind: Presentation.Kind, _ comment: Comment? = nil,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        expectUpToDate(comment, sourceLocation: sourceLocation)
        #expect(page.shown.kind == kind, comment, sourceLocation: sourceLocation)
        #expect(page.shown.track == reported, comment, sourceLocation: sourceLocation)
        if let id = reported?.artworkID {
            #expect(cover.shown == CoverShown(face: .artwork(id), hasImage: true, hasTint: true), comment,
                    sourceLocation: sourceLocation)
        }
    }
}

extension CoverShown {
    init(face: ArtworkHold.Face, hasImage: Bool, hasTint: Bool) {
        self.face = face
        self.hasImage = hasImage
        self.hasTint = hasTint
    }
}
