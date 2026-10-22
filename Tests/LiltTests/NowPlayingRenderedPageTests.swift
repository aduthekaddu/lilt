import AppKit
import ObjectiveC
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
///
/// Expanding through the real controller asks AppKit for a global mouse monitor. A click
/// anywhere else on the Mac would collapse the island, so the fixture keeps that call from
/// installing one. Each pass stops after `OffscreenIsland.passLimit` seconds.
@MainActor
@Suite("Rendered Now Playing page")
struct NowPlayingRenderedPageTests {
    @Test func openPageRendersEachNewTrack() async throws {
        // Four new view trees. A single tree can keep a lucky observer order for every skip.
        for _ in 1...4 {
            let page = OffscreenIsland()
            defer { page.close() }
            let deadline = Date().addingTimeInterval(OffscreenIsland.passLimit)
            try await page.open(showing: .springConstant, word: "Spring Constant", until: deadline)
            try await page.change(to: .interruptible, word: "Interruptible Transitions (Extended Mix)", until: deadline)
            try await page.change(to: .springConstant, word: "Spring Constant", until: deadline)
        }
    }
}

/// Real island views in a window that stays off screen and is never ordered front.
@MainActor
final class OffscreenIsland {
    /// Opening, the cover pause, and both track changes share this budget.
    static let passLimit: TimeInterval = 8

    let window: NSWindow
    let hosting: NSHostingView<IslandEnvironment>
    let controller: IslandController
    let source: NowPlayingSource
    private var bridge = Bridge()
    private var closed = false
    private let clicksBlocked: Bool

    init() {
        clicksBlocked = ClickShield.shared.begin()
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
        guard !closed else { return }
        closed = true
        source.stop()
        controller.send(.command(.collapse))
        window.contentView = nil
        window.close()
        ClickShield.shared.end()
    }

    /// Show `track` on the open Now Playing page and wait until the page has drawn its title.
    func open(showing track: Track, word: String, until deadline: Date) async throws {
        try proveOutsideClicksDoNotReachTheIsland()
        feed(track)
        controller.send(.command(.expand))
        controller.send(.pointerEntered)
        controller.send(.selectPage(.activity(NowPlayingSource.activityID)))
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
        try await expectRendered(word, until: deadline)
        // The cover is mounted with the page. Give its `onChange` a moment to be in place,
        // and let the opening fade finish, before the track change that has to flush.
        await pump(0.6, until: deadline)
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
    }

    /// One bridge line: the new track and, when the cover id changed, its image. Then the
    /// page must draw the new title. Waiting does not repair a page that rendered the old one.
    func change(to track: Track, word: String, until deadline: Date) async throws {
        feed(track)
        try #require(modelTitle() == track.title, "The source did not apply \(track.title). Model is \(modelTitle()).")
        await pump(0.45, until: deadline)
        try await expectRendered(word, until: deadline)
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
    }

    /// The controller installs its monitor by calling `NSEvent.addGlobalMonitorForEvents`.
    /// While the shield is up that call returns a stand-in and installs nothing.
    private func proveOutsideClicksDoNotReachTheIsland() throws {
        try #require(clicksBlocked, "The fixture could not block outside clicks.")
        let probe = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in }
        defer { if let probe { NSEvent.removeMonitor(probe) } }
        try #require(probe is MonitorStandIn, "A click outside the test would collapse the island.")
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

    private func expectRendered(_ word: String, until deadline: Date) async throws {
        var lines: [String] = []
        var failure: String?
        var image: CGImage?
        var pixels = 0
        while Date() < deadline {
            hosting.layoutSubtreeIfNeeded()
            guard let shot = captureTitle() else {
                failure = "The title area could not be captured."
                image = nil
                pixels = 0
                await pump(0.05, until: deadline)
                continue
            }
            image = shot.image
            pixels = shot.pixels
            let remaining = deadline.timeIntervalSinceNow
            let read = await TitleReader.recognize(shot.image, within: max(0.05, remaining))
            lines = read.lines
            failure = read.error
            if read.error == nil, Self.shows(word, read.lines) { return }
            if Date() >= deadline { break }
            await pump(0.05, until: deadline)
        }
        try fail(word, lines: lines, error: failure, image: image, pixels: pixels)
    }

    /// Sleeps so the main actor can apply SwiftUI updates. A plain run-loop spin does not.
    /// The sleep stops at `deadline`, so a pass cannot run past `passLimit`.
    private func pump(_ seconds: TimeInterval, until deadline: Date) async {
        let end = min(deadline, Date().addingTimeInterval(seconds))
        while Date() < end {
            let slice = min(0.02, end.timeIntervalSinceNow)
            if slice <= 0 { break }
            try? await Task.sleep(for: .seconds(slice))
        }
    }

    private func fail(_ word: String, lines: [String], error: String?, image: CGImage?, pixels: Int) throws {
        let path = image.map(Self.writeBitmap) ?? "no bitmap"
        if let data = image.flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) {
            Attachment.record([UInt8](data), named: "rendered-title.png")
        }
        let drawn = lines.joined(separator: " | ")
        var note = "wanted \(word) in \(hosting.bounds.debugDescription), model \(modelTitle()), pixels \(pixels), drew [\(drawn)], bitmap \(path)"
        if let error {
            note += ", recognition error: \(error)"
        }
        try #require(Self.shows(word, lines), Comment(rawValue: note))
    }

    /// The title line of the open Now Playing page, in the hosting view's bounds.
    /// The row is centred on the artwork, and the line sits above its byline.
    private func titleBand() -> CGRect {
        let bounds = hosting.bounds
        let notch = controller.layout.notch
        let openSize = controller.layout.openSize
        let island = IslandLayout.expandedSize(for: .nowPlaying, notch: notch, openSize: openSize)
        let spacing = OpenSpacing(openSize)
        let art = MorphMetrics.size(.artwork, template: .nowPlaying, stage: .expanded)
        let bars = MorphMetrics.size(.bars, template: .nowPlaying, stage: .expanded)
        let columnGap: CGFloat = 13
        let trailingGap: CGFloat = 8
        let width = CGFloat(island.width) - spacing.horizontal * 2 - CGFloat(art.width) - columnGap - trailingGap - CGFloat(bars.width)
        let x = (bounds.width - CGFloat(island.width)) / 2 + spacing.horizontal + CGFloat(art.width) + columnGap
        let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let bylineFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let titleHeight = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
        let bylineHeight = ceil(bylineFont.ascender - bylineFont.descender + bylineFont.leading)
        let stack = titleHeight + 2 + bylineHeight
        let fromTop = CGFloat(notch.height) + spacing.top + (CGFloat(art.height) - stack) / 2 - 1
        let height = titleHeight + 1
        let y = hosting.isFlipped ? fromTop : bounds.height - fromTop - height
        return CGRect(x: x, y: y, width: width, height: height).integral
    }

    /// The title band, resampled to `cropScale` points so the screen's backing scale is not
    /// part of what Vision sees.
    private func captureTitle() -> (image: CGImage, pixels: Int)? {
        let crop = titleBand()
        guard crop.width > 2, crop.height > 2,
              let rep = hosting.bitmapImageRepForCachingDisplay(in: crop) else { return nil }
        hosting.cacheDisplay(in: crop, to: rep)
        guard let raw = rep.cgImage else { return nil }
        let pixels = Self.ink(rep)
        let width = max(1, Int((crop.width * Self.cropScale).rounded()))
        let height = max(1, Int((crop.height * Self.cropScale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        return (image, pixels)
    }

    /// The drawn words match the title when they contain it, when an ellipsis hides its tail,
    /// or when a scrolling line shows a long contiguous piece of it. The scroll clips the line
    /// and fades both edges, so the piece can start or end anywhere and the first or last glyph
    /// may be missing or wrong. Each poll is one frame: any piece is enough, and the next frame
    /// may show a different piece. Matching ignores case.
    ///
    /// Twelve characters is longer than any span the fixture titles share, so a piece of the
    /// previous title cannot satisfy the match for the next one.
    private static func shows(_ word: String, _ lines: [String]) -> Bool {
        let expected = fold(word)
        guard !expected.isEmpty else { return false }
        let folded = lines.map(fold).filter { !$0.isEmpty }
        let drawn = folded.joined(separator: " ")
        if drawn.contains(expected) { return true }
        if ellipsisPrefix(drawn, of: expected) { return true }
        if folded.contains(where: { ellipsisPrefix($0, of: expected) }) { return true }
        if clippedPiece(drawn, of: expected) { return true }
        return folded.contains { clippedPiece($0, of: expected) }
    }

    /// A trailing ellipsis, as Reduce Motion draws it. The text in front of the mark has to be
    /// a prefix of the title.
    private static func ellipsisPrefix(_ drawn: String, of expected: String) -> Bool {
        guard let prefix = droppingTrailingEllipsis(drawn), prefix.count >= 8 else { return false }
        return expected.hasPrefix(prefix)
    }

    /// How many characters of the title a clipped line has to show. The open-page titles in
    /// this test share no span this long.
    private static let clippedPieceMinimum = 12

    /// A window of the title, as the scrolling line draws it. The recognised line is that
    /// window, apart from one faded glyph at either edge. The window has to be most of what
    /// was read, and at least `clippedPieceMinimum` characters.
    private static func clippedPiece(_ drawn: String, of expected: String) -> Bool {
        for core in edgeCores(drawn) where core.count >= clippedPieceMinimum && expected.contains(core) {
            return true
        }
        return false
    }

    /// The line as read, and with a faded glyph dropped at the leading edge, the trailing edge, or both.
    private static func edgeCores(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var cores = [text]
        let withoutFirst = String(text.dropFirst())
        let withoutLast = String(text.dropLast())
        if !withoutFirst.isEmpty { cores.append(withoutFirst) }
        if !withoutLast.isEmpty { cores.append(withoutLast) }
        if text.count >= 2 {
            let withoutEdges = String(withoutFirst.dropLast())
            if !withoutEdges.isEmpty { cores.append(withoutEdges) }
        }
        return cores
    }

    private static func fold(_ text: String) -> String {
        text.lowercased(with: Locale(identifier: "en_US")).split { $0.isWhitespace }.joined(separator: " ")
    }

    /// The text before a trailing ellipsis. Nil when the line does not end in one.
    private static func droppingTrailingEllipsis(_ text: String) -> String? {
        let marks: Set<Character> = ["…", "⋯", ".", "·", "•"]
        var end = text.endIndex
        var sawMark = false
        while end > text.startIndex {
            let previous = text.index(before: end)
            let character = text[previous]
            if character == " " || character == "\u{00A0}" {
                if sawMark {
                    end = previous
                    continue
                }
                break
            }
            if marks.contains(character) {
                sawMark = true
                end = previous
                continue
            }
            break
        }
        guard sawMark else { return nil }
        let prefix = String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? nil : prefix
    }

    private static func ink(_ rep: NSBitmapImageRep) -> Int {
        guard let data = rep.bitmapData else { return 0 }
        let count = rep.bytesPerRow * rep.pixelsHigh
        var pixels = 0
        for index in stride(from: 0, to: count, by: 16) where data[index] != 0 { pixels += 1 }
        return pixels
    }

    private static func writeBitmap(_ image: CGImage) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-rendered-title-\(UUID().uuidString).png")
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return "could not encode \(url.path)"
        }
        do {
            try data.write(to: url)
            return url.path
        } catch {
            return "could not write \(url.path) (\(error))"
        }
    }

    /// Points of the title band per pixel of the image Vision reads. Independent of the display.
    private static let cropScale: CGFloat = 3
}

/// Words drawn in a title image. `error` is set when Vision fails, so a failure is not
/// reported as an empty page.
private struct ReadText: Sendable {
    var lines: [String]
    var error: String?
}

/// Text recognition off the main actor. The caller keeps polling until its own deadline.
private enum TitleReader {
    static func recognize(_ image: CGImage, within seconds: TimeInterval) async -> ReadText {
        let slot = ReadSlot()
        DispatchQueue.global(qos: .userInitiated).async {
            slot.set(read(image))
        }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let read = slot.get() { return read }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if let read = slot.get() { return read }
        return ReadText(lines: [], error: "text recognition passed the deadline")
    }

    private static func read(_ image: CGImage) -> ReadText {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        request.automaticallyDetectsLanguage = false
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        // 0.01 was chosen empirically. The documented default is 0.0.
        request.minimumTextHeight = 0.01
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ReadText(lines: [], error: String(describing: error))
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return ReadText(lines: lines, error: nil)
    }
}

/// Holds one recognition result published from a background queue.
private final class ReadSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ReadText?
    func set(_ read: ReadText) {
        lock.lock()
        value = read
        lock.unlock()
    }
    func get() -> ReadText? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Returned in place of a global mouse monitor. Removing it does nothing.
private final class MonitorStandIn: NSObject {}

/// While a fixture is alive, the island's outside-click mask does not install a monitor.
/// Other masks still do. The real controller is otherwise unchanged.
private final class ClickShield: @unchecked Sendable {
    static let shared = ClickShield()
    private let lock = NSLock()
    private var depth = 0
    private var originalAdd: IMP?
    private var originalRemove: IMP?
    private var swappedAdd: IMP?
    private var swappedRemove: IMP?

    private static let addSelector = #selector(NSEvent.addGlobalMonitorForEvents(matching:handler:))
    private static let removeSelector = #selector(NSEvent.removeMonitor(_:))
    private typealias AddMonitor = @convention(c) (AnyObject, Selector, UInt64, AnyObject) -> AnyObject?
    private typealias RemoveMonitor = @convention(c) (AnyObject, Selector, AnyObject) -> Void

    func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if depth > 0 {
            depth += 1
            return true
        }
        guard install() else { return false }
        depth = 1
        return true
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard depth > 0 else { return }
        depth -= 1
        if depth == 0 { restore() }
    }

    private func install() -> Bool {
        guard let addMethod = class_getClassMethod(NSEvent.self, Self.addSelector),
              let removeMethod = class_getClassMethod(NSEvent.self, Self.removeSelector) else { return false }
        let clicks = NSEvent.EventTypeMask([.leftMouseDown, .rightMouseDown]).rawValue
        let savedAdd = method_getImplementation(addMethod)
        let savedRemove = method_getImplementation(removeMethod)
        let addCall = unsafeBitCast(savedAdd, to: AddMonitor.self)
        let removeCall = unsafeBitCast(savedRemove, to: RemoveMonitor.self)
        let addSelector = Self.addSelector
        let removeSelector = Self.removeSelector

        let addBlock: @convention(block) (AnyObject, UInt64, AnyObject) -> AnyObject? = { _, mask, handler in
            if mask == clicks { return MonitorStandIn() }
            return addCall(NSEvent.self, addSelector, mask, handler)
        }
        let removeBlock: @convention(block) (AnyObject, AnyObject) -> Void = { _, monitor in
            if monitor is MonitorStandIn { return }
            removeCall(NSEvent.self, removeSelector, monitor)
        }
        let newAdd = imp_implementationWithBlock(addBlock)
        let newRemove = imp_implementationWithBlock(removeBlock)
        method_setImplementation(addMethod, newAdd)
        method_setImplementation(removeMethod, newRemove)
        originalAdd = savedAdd
        originalRemove = savedRemove
        swappedAdd = newAdd
        swappedRemove = newRemove
        return true
    }

    private func restore() {
        if let method = class_getClassMethod(NSEvent.self, Self.addSelector),
           let original = originalAdd, let swapped = swappedAdd,
           method_getImplementation(method) == swapped {
            method_setImplementation(method, original)
            imp_removeBlock(swapped)
        }
        if let method = class_getClassMethod(NSEvent.self, Self.removeSelector),
           let original = originalRemove, let swapped = swappedRemove,
           method_getImplementation(method) == swapped {
            method_setImplementation(method, original)
            imp_removeBlock(swapped)
        }
        originalAdd = nil
        originalRemove = nil
        swappedAdd = nil
        swappedRemove = nil
    }
}
