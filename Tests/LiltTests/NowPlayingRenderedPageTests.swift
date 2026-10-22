import AppKit
import SwiftUI
import Testing
import Vision
@testable import Lilt
import LiltCore

/// The open Now Playing page, drawn by Lilt's views in a hosting view that is never ordered
/// front. `NowPlayingPageTests` re-reads inside every notification. SwiftUI does that only
/// sometimes, so this test reads the words the real page drew.
///
/// Each pass opens the page on one track, then changes tracks twice. The new cover is in
/// the same bridge line as the new title. Without the registrar the page can keep drawing
/// the previous title. The pass is repeated because that depends on observer order.
///
/// The accessibility tree is empty while the window is off screen, so the check reads the
/// rendered words. The text swap is a real animation, and the check waits on the wall clock
/// until that swap has had time to finish. It does not advance the controller's timers or
/// artwork expiry. The scrubber's clock follows `TimelineView`'s date, so the check is the title.
@MainActor
@Suite("Rendered Now Playing page")
struct NowPlayingRenderedPageTests {
    @Test func openPageRendersEachNewTrack() async throws {
        // Four new view trees. A single tree can keep a lucky observer order for every skip.
        for _ in 1...4 {
            let page = OffscreenIsland()
            defer { page.close() }
            try await page.open(showing: .springConstant, word: "Spring Constant")
            try await page.change(to: .interruptible, word: "Interruptible")
            try await page.change(to: .springConstant, word: "Spring Constant")
        }
    }
}

/// Real island views in a window that stays off screen and is never ordered front.
@MainActor
final class OffscreenIsland {
    let window: NSWindow
    let hosting: NSHostingView<IslandEnvironment>
    let controller: IslandController
    let source: NowPlayingSource
    private var bridge = Bridge()

    init() {
        _ = NSApplication.shared
        let artwork = ArtworkProvider()
        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem(preset: .lively, reduceMotion: false))
        // The bars are not part of this check. Still mode keeps them from animating.
        controller.state.visualizerMode = .still
        let actions = IslandActions()
        let hosting = NSHostingView(rootView: IslandEnvironment(
            state: controller.state, actions: actions, artwork: artwork
        ) { event in
            controller.send(event)
        })
        let size = controller.canvasSize
        let window = NSWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let host = ActivityHost(controller: controller)
        let source = NowPlayingSource(artwork: artwork)
        source.peeksOnTrackChange = true
        source.start(host)
        self.window = window
        self.hosting = hosting
        self.controller = controller
        self.source = source
    }

    func close() {
        source.stop()
        controller.send(.command(.collapse))
        if window.isVisible { window.orderOut(nil) }
        window.contentView = nil
    }

    /// Show `track` on the open Now Playing page and wait until the page has drawn its title.
    func open(showing track: Track, word: String) async throws {
        feed(track)
        controller.send(.command(.expand))
        controller.send(.pointerEntered)
        controller.send(.selectPage(.activity(NowPlayingSource.activityID)))
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
        try await expectRendered(word, within: 4)
        // The cover is mounted with the page. Give its `onChange` a moment to be in place,
        // and let the opening fade finish, before the track change that has to flush.
        await pump(0.6)
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
    }

    /// One bridge line: the new track and, when the cover id changed, its image. Then the
    /// page must draw the new title. Waiting does not repair a page that rendered the old one.
    func change(to track: Track, word: String) async throws {
        feed(track)
        try #require(modelTitle() == track.title, "The source did not apply \(track.title). Model is \(modelTitle()).")
        await pump(0.45)
        try await expectRendered(word, within: 1.5)
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
    }

    private func feed(_ track: Track) {
        let now = Date()
        source.receive(bridge.state(track, playing: true, elapsed: 0, at: now), at: now)
    }

    private func modelTitle() -> String {
        guard let activity = controller.model.activities[NowPlayingSource.activityID],
              case .nowPlaying(let content) = activity.content else { return "none" }
        return content.title
    }

    private func expectRendered(_ word: String, within seconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        var shot = snapshot(hosting)
        while !Self.shows(word, shot.lines), Date() < deadline {
            await pump(0.05)
            hosting.layoutSubtreeIfNeeded()
            shot = snapshot(hosting)
        }
        let drawn = shot.lines.joined(separator: " | ")
        try #require(
            Self.shows(word, shot.lines),
            Comment(rawValue: "wanted \(word) in \(hosting.bounds.debugDescription), model \(modelTitle()), pixels \(shot.pixels), drew [\(drawn)]"))
    }

    /// Sleeps so the main actor can apply SwiftUI updates. A plain run-loop spin does not.
    private func pump(_ seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Every word of the title has to be among the lines. OCR may split a title across lines.
    private static func shows(_ word: String, _ lines: [String]) -> Bool {
        let text = lines.joined(separator: " ")
        return word.split(separator: " ").allSatisfy { text.contains($0) }
    }
}

private struct Snapshot {
    var lines: [String]
    var pixels: Int
}

/// Words drawn by `view`. The accessibility tree stays empty while the window is not on screen.
@MainActor
private func snapshot(_ view: NSView) -> Snapshot {
    let bounds = view.bounds
    guard bounds.width > 1, bounds.height > 1,
          let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return Snapshot(lines: [], pixels: 0) }
    view.cacheDisplay(in: bounds, to: rep)
    var pixels = 0
    if let data = rep.bitmapData {
        let count = rep.bytesPerRow * rep.pixelsHigh
        for i in stride(from: 0, to: count, by: 16) where data[i] != 0 { pixels += 1 }
    }
    guard let image = rep.cgImage else { return Snapshot(lines: [], pixels: pixels) }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    // The title is a small fraction of the canvas. The default minimum drops it.
    request.minimumTextHeight = 0.01
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    guard (try? handler.perform([request])) != nil else { return Snapshot(lines: [], pixels: pixels) }
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return Snapshot(lines: lines, pixels: pixels)
}
