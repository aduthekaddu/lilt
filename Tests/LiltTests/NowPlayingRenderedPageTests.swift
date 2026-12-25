import AppKit
import ObjectiveC
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// The open Now Playing page, drawn by Lilt's views in a hosting view that is never ordered
/// front. `NowPlayingPageTests` re-reads inside every notification. SwiftUI does that only
/// sometimes, so this test looks at the title the real page drew.
///
/// Each pass opens the page on one track, then changes tracks twice. The new cover is in
/// the same bridge line as the new title. Without the registrar the page can keep drawing
/// the previous title. The pass is repeated because that depends on observer order.
///
/// The accessibility tree is empty while the window is off screen, so the check compares the
/// title's pixels with the same words drawn by a plain `Text` (`TitleInk`). The text swap is a
/// real animation, and the check waits on the wall clock until that swap has had time to finish.
/// It does not advance the controller's timers or artwork expiry. The scrubber's clock follows
/// `TimelineView`'s date, so the check is the title.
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
            try await page.open(showing: .springConstant, until: deadline)
            try await page.change(to: .interruptible, until: deadline)
            try await page.change(to: .springConstant, until: deadline)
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
    /// The last title the page was seen to draw, named when the page is stuck on it.
    private var shownTitle: String?
    private let clicksBlocked: Bool

    init() {
        clicksBlocked = ClickShield.shared.begin()
        _ = NSApplication.shared
        let artwork = ArtworkProvider()
        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem(preset: .lively, reduceMotion: false),
            // Wide enough that no title in this test scrolls: a moving line has no one picture.
            openSize: .large)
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
    func open(showing track: Track, until deadline: Date) async throws {
        try proveOutsideClicksDoNotReachTheIsland()
        feed(track)
        controller.send(.command(.expand))
        controller.send(.pointerEntered)
        controller.send(.selectPage(.activity(NowPlayingSource.activityID)))
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
        try await expectRendered(track.title, until: deadline)
        // The cover is mounted with the page. Give its `onChange` a moment to be in place,
        // and let the opening fade finish, before the track change that has to flush.
        await pump(0.6, until: deadline)
        try #require(!window.isVisible, "The hosting window was ordered onto the screen.")
    }

    /// One bridge line: the new track and, when the cover id changed, its image. Then the
    /// page must draw the new title. Waiting does not repair a page that rendered the old one.
    func change(to track: Track, until deadline: Date) async throws {
        feed(track)
        try #require(modelTitle() == track.title, "The source did not apply \(track.title). Model is \(modelTitle()).")
        await pump(0.45, until: deadline)
        try await expectRendered(track.title, until: deadline)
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

    private func expectRendered(_ title: String, until deadline: Date) async throws {
        let wanted = try TitleInk(of: title, in: titleBand().size)
        var drawn: TitleInk?
        while Date() < deadline {
            hosting.layoutSubtreeIfNeeded()
            let ink = try TitleInk(in: titleBand(), of: hosting)
            if ink.matches(wanted) {
                shownTitle = title
                return
            }
            drawn = ink
            await pump(0.05, until: deadline)
        }
        var note = "The page never drew \(title). The model holds \(modelTitle())."
        if let shownTitle, let drawn, drawn.matches(try TitleInk(of: shownTitle, in: titleBand().size)) {
            note += " The page still draws \(shownTitle)."
        }
        note += " Ink \(drawn?.box.debugDescription ?? "none") in the band \(titleBand()), wanted \(wanted.box)."
        // Kept only when `swift test` is given `--attachments-path`.
        for (ink, name) in [(wanted, "wanted-title.png"), (drawn, "drawn-title.png")] {
            if let png = ink?.bitmap.representation(using: .png, properties: [:]) { Attachment.record([UInt8](png), named: name) }
        }
        try #require(Bool(false), Comment(rawValue: note))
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
}

/// The painted pixels of one line of white text on black, without the empty space around it, so
/// two drawings of the same words compare equal wherever they sit.
@MainActor
private struct TitleInk {
    /// The captured area, and where the ink is in it, in pixels.
    let bitmap: NSBitmapImageRep
    let box: CGRect
    private var levels: [Int] = []

    /// `title` as the open page should draw it, rendered on its own.
    init(of title: String, in size: CGSize) throws {
        let text = Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).fixedSize()
        let hosting = NSHostingView(rootView: text
            .frame(width: size.width, height: size.height, alignment: .leading).background(.black))
        // The same kind of window as the page's, so both are drawn at the same scale.
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        try self.init(in: hosting.bounds, of: hosting)
        try #require(!levels.isEmpty, "The reference for \(title) is blank.")
    }

    /// What `view` draws in `area`.
    init(in area: CGRect, of view: NSView) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: area))
        view.cacheDisplay(in: area, to: bitmap)
        self.bitmap = bitmap
        let bytes = try #require(bitmap.bitmapData)
        // The red channel stands for all three: the text is white on black.
        func level(_ x: Int, _ y: Int) -> Int { Int(bytes[y * bitmap.bytesPerRow + x * bitmap.bitsPerPixel / 8]) }
        var (left, top, right, bottom) = (bitmap.pixelsWide, bitmap.pixelsHigh, 0, 0)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where level(x, y) > 25 {
                (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x + 1), max(bottom, y + 1))
            }
        }
        guard left < right else {
            box = .zero
            return
        }
        box = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        levels = (top..<bottom).flatMap { y in (left..<right).map { level($0, y) } }
    }

    /// The same words: the ink has the same size and all but the same pixels. A finished title
    /// differs by nothing; the small allowance is for smoothing. Other words of the same length,
    /// and a title still fading in, differ by far more.
    func matches(_ other: TitleInk) -> Bool {
        guard !levels.isEmpty, box.size == other.box.size else { return false }
        let difference = zip(levels, other.levels).reduce(0) { $0 + abs($1.0 - $1.1) }
        return Double(difference) < 0.05 * Double(other.levels.reduce(0, +))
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
