import AppKit
import LiltCore
import Testing
@testable import Lilt

/// The real island drawn off screen while two fingers that exist only in this process swipe it. The
/// tests draw the frames of a glide themselves, so each picture is of a known moment.
@MainActor
@Suite("Pages under the fingers", .serialized)
struct PageSwipeViewTests {
    /// In every frame of a drag and of the glide after it, the island shows the two pages side by side,
    /// each the same picture as at rest, and black between them. So nothing of a page changes, fades,
    /// lags or stays behind, whether SwiftUI draws it in the page or in the layer of shared elements.
    @Test(arguments: [(ActivityID("music"), 1.0), ("build", -1)])
    func everyFrameIsTheTwoPagesSideBySide(to: ActivityID, direction: Double) async throws {
        let arriving = try await SwipedIsland.atRest(on: to)
        let island = SwipedIsland(on: "tea")
        defer { island.close() }
        let leaving = try await island.atRest()
        island.down()
        // The first ten points only tell the direction.
        island.move(10 * direction)
        for moved in stride(from: 40.0, through: 200, by: 40) {
            island.move(40 * direction)
            try await island.draw()
            #expect(try island.stray([(leaving, moved * direction), (arriving, (moved - SwipedIsland.distance) * direction)]) == nil, "held at \(moved)")
        }
        island.lift()
        #expect(island.controller.model.expansion.page == .activity(to))
        for left in [230.0, 180, 120, 60, 20, 5, 0] {
            island.glide(untilLeft: left)
            try await island.draw()
            #expect(try island.stray([(arriving, -left * direction), (leaving, (SwipedIsland.distance - left) * direction)]) == nil, "gliding, \(left) left")
        }
        // Clearing up afterwards changes nothing but the header, which has had no time to fade.
        island.runTimers()
        #expect(island.controller.model.pageSwipe == .idle && island.controller.state.slide == nil)
        try await island.settle()
        #expect(try island.stray([(arriving, 0)]) == nil)
        #expect(island.controller.state.geometry == arriving.geometry)
        #expect(island.controller.pendingWork == 0)
    }

    /// The pages, the way between them and the outline all change with the open size. A page that slides in
    /// ends exactly where its button would have put it, down to its last row.
    @Test(arguments: [OpenSize.compact, .large], [(ActivityID("music"), 1.0), ("build", -1)])
    func aSwipeTurnsOnePageAtEveryOpenSize(openSize: OpenSize, to: (page: ActivityID, direction: Double)) async throws {
        let whole = CGFloat(IslandLayout.expandedSize(for: .nowPlaying, notch: SwipedIsland.notch, openSize: openSize).height)
        let there = SwipedIsland(on: to.page, openSize: openSize, height: whole)
        defer { there.close() }
        let arriving = try await there.atRest()
        let island = SwipedIsland(on: "tea", openSize: openSize, height: whole)
        defer { island.close() }
        let leaving = try await island.atRest()
        let moved = (island.distance * 0.6).rounded()
        island.down()
        island.move(10 * to.direction)
        island.move(moved * to.direction)
        try await island.draw()
        let rows = 36..<Int(whole)
        #expect(try island.stray([(leaving, moved * to.direction), (arriving, (moved - island.distance) * to.direction)], rows: rows) == nil)
        island.lift()
        #expect(island.controller.model.expansion.page == .activity(to.page))
        island.glide(untilLeft: 0)
        try await island.draw()
        #expect(island.controller.state.geometry == arriving.geometry)
        #expect(try island.stray([(arriving, 0)], rows: rows) == nil)
        island.runTimers()
        try await island.settle()
        #expect(island.controller.model.pageSwipe == .idle && island.controller.model.expansion.page == .activity(to.page))
        #expect(try island.stray([(arriving, 0)], rows: rows) == nil)
    }

    /// Issue #25: on the first frame of a pull past the first page the close button went, the progress
    /// track got shorter and a second icon showed.
    @Test(arguments: [ActivityID("music"), "build"])
    func pullingPastTheEndOnlyMovesThePage(page: ActivityID) async throws {
        let island = SwipedIsland(on: page, with: SwipedIsland.activities.filter { $0.id == page })
        defer { island.close() }
        let rest = try await island.atRest()
        island.down()
        island.move(10)
        // Past the end the page moves less than the fingers: this far moves it 8 points.
        let share = 8 / SwipedIsland.distance
        island.move((1 / (1 - share) - 1) / 0.55 * SwipedIsland.distance)
        try #require(abs(island.controller.state.slide!.offset * SwipedIsland.distance - 8) < 1e-6)
        for _ in 0..<5 {
            try await island.draw()
            #expect(try island.stray([(rest, 8)]) == nil)
            #expect(try island.stray([(rest, 0)], rows: SwipedIsland.header) == nil)
        }
        island.lift()
        for left in [6.0, 3, 0] {
            island.glide(untilLeft: left)
            try await island.draw()
            #expect(try island.stray([(rest, left)]) == nil)
        }
        #expect(island.controller.model.expansion.page == .activity(page))
    }

    /// Fingers that catch a gliding page hold it where it is. An animation left running would carry it on.
    @Test func aCaughtPageStandsStill() async throws {
        let music = try await SwipedIsland.atRest(on: "music")
        let island = SwipedIsland(on: "tea")
        defer { island.close() }
        let tea = try await island.atRest()
        island.down()
        for _ in 0..<20 { island.move(10, in: 0.03) }
        island.lift()
        island.glide(untilLeft: 120)
        try await island.draw()
        island.down()
        for _ in 0..<8 {
            try await island.draw()
            #expect(try island.stray([(music, -120), (tea, SwipedIsland.distance - 120)]) == nil)
        }
        island.move(10)
        island.move(30)
        try await island.draw()
        #expect(try island.stray([(music, -90), (tea, SwipedIsland.distance - 90)]) == nil)
        island.lift()
    }

    /// Also when the whole Mac reduces motion: SwiftUI then replaces every transition that may move something.
    @Test(arguments: [false, true])
    func withReduceMotionNothingSlidesAndOneSwipeChangesOnePage(onTheWholeMac: Bool) async throws {
        try await withMacReducingMotion(onTheWholeMac) {
            let island = SwipedIsland(on: "tea", motion: MotionSystem(reduceMotion: true))
            defer { island.close() }
            let rest = try await island.atRest()
            island.down()
            for _ in 0..<20 { island.move(10, in: 0.03) }
            try await island.draw()
            #expect(try island.stray([(rest, 0)]) == nil)
            island.lift()
            #expect(island.controller.model.expansion.page == .activity("music"))
            // The new page's cover fades in where it stays, and the old page is gone before it is half in.
            var covers: [ClosedRange<Double>] = [], rings: [Int] = []
            await until(looks: 100) {
                guard let picture = try? island.picture(), let cover = picture.cover() else { return false }
                covers.append(cover)
                rings.append(picture.ring())
                return covers.count == 5
            }
            #expect(rings.allSatisfy { $0 < 24 }, "The old page's ring, 241 at rest: \(rings).")
            let music = try await SwipedIsland.atRest(on: "music")
            let atRest = try #require(music.picture.cover())
            #expect(covers == Array(repeating: atRest, count: 5))
            island.runTimers()
            #expect(island.controller.model.pageSwipe == .idle)
        }
    }

    /// A page that ends under the fingers, a menu and a page button leave no page half way.
    @Test(arguments: [IslandEvent.end("tea"), .end("music"), .menuTracking(true), .selectPage(.activity("build"))])
    func whateverInterruptsASwipeLeavesAWholePage(event: IslandEvent) async throws {
        let island = SwipedIsland(on: "tea")
        defer { island.close() }
        island.down()
        for _ in 0..<12 { island.move(10, in: 0.03) }
        try await island.draw()
        island.controller.send(event)
        island.glide(to: 0.4)
        island.runTimers()
        #expect(island.controller.model.pageSwipe == .idle)
        try await island.settle()
        guard case .activity(let id)? = island.controller.model.expansion.page else {
            Issue.record("on \(String(describing: island.controller.model.expansion.page))")
            return
        }
        #expect(try island.stray([(try await SwipedIsland.atRest(on: id), 0)]) == nil)
    }
}

/// `DrawnIsland`, open on one of its pages (Now Playing, a timer, a script, Home), and two fingers. The
/// reducer's timers and the frames of a glide wait for the test, so each picture is of a known moment.
@MainActor
final class SwipedIsland {
    private let island: DrawnIsland
    private var drawFrame: ((TimeInterval) -> Void)?
    private var timers: [DispatchWorkItem] = []
    private var time: TimeInterval = 100
    var controller: IslandController { island.controller }

    nonisolated static let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
    /// At the Standard open size.
    nonisolated static let distance = IslandLayout.pageDistance(notch: notch)
    var distance: Double { IslandLayout.pageDistance(notch: Self.notch, openSize: controller.layout.openSize) }

    nonisolated private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static let activities = [
        Activity(id: "music", source: "test", priority: .urgent,
                 content: .nowPlaying(NowPlayingContent(title: "Notch", artist: "Lilt", isPlaying: false, duration: 200, elapsed: 80,
                                                        elapsedAnchor: start, artworkID: "cover")), startedAt: start),
        Activity(id: "tea", source: "test", priority: .active,
                 content: .timer(TimerContent(label: "Tea", duration: 600, phase: .paused(remaining: 300))), startedAt: start),
        Activity(id: "build", source: "test", priority: .ambient,
                 content: .generic(GenericContent(title: "Building", subtitle: "3 of 9", symbol: "hammer", progress: 0.4)), startedAt: start),
    ]

    /// A page at rest, as its button would show it.
    struct Rest {
        let picture: DrawnIsland.Picture
        let geometry: IslandGeometry
    }

    private static var known: [ActivityID: Rest] = [:]

    static func atRest(on page: ActivityID) async throws -> Rest {
        if let rest = known[page] { return rest }
        let island = SwipedIsland(on: page)
        defer { island.close() }
        let rest = try await island.atRest()
        known[page] = rest
        return rest
    }

    func atRest() async throws -> Rest {
        try await settle()
        return Rest(picture: try picture(), geometry: controller.state.geometry)
    }

    init(on page: ActivityID, with activities: [Activity] = SwipedIsland.activities, motion: MotionSystem = MotionSystem(),
         openSize: OpenSize = .standard, height: CGFloat = CGFloat(SwipedIsland.bodies.upperBound)) {
        island = DrawnIsland(MotionSystem(), height: height)
        controller.updateMotion(motion)
        controller.updateOpenSize(openSize)
        controller.watchClicks = { _ in nil }
        controller.after = { [weak self] _, work in self?.timers.append(work) }
        controller.everyFrame = { [weak self] draw in
            self?.drawFrame = draw
            return { self?.drawFrame = nil }
        }
        for activity in activities { controller.send(.upsert(activity, alert: false)) }
        controller.send(.pointerEntered)
        controller.send(.command(.expand))
        controller.send(.selectPage(.activity(page)))
    }

    func settle() async throws {
        // Drawing takes the main thread from the other suites, so not before the springs have come to rest.
        await until(looks: 300) { controller.pendingWork == 0 }
        try await island.settle()
    }

    func close() { island.close() }

    func down() { controller.pageSwipeBegan(at: time) }

    func move(_ x: Double, in seconds: TimeInterval = 0.05) {
        time += seconds
        controller.send(.pageSwipe(.moved(x: x, y: 0, at: time)))
    }

    func lift() { controller.send(.pageSwipe(.lifted(at: time))) }

    /// Draws the glide's frame that many seconds in.
    func glide(to elapsed: TimeInterval) { drawFrame?(elapsed) }

    /// Draws the frame in which the page has that many points left to go.
    func glide(untilLeft points: Double) {
        guard case .settling(let settle) = controller.model.pageSwipe else { return }
        var early = 0.0, late = settle.glide.duration
        for _ in 0..<60 {
            let middle = (early + late) / 2
            if abs(settle.glide.offset(at: middle)) * distance > points { early = middle } else { late = middle }
        }
        glide(to: late)
    }

    /// Lets the timers that are still wanted run out.
    func runTimers() {
        let due = timers
        timers = []
        due.forEach { $0.perform() }
    }

    /// Gives SwiftUI a frame's time to take in what changed.
    func draw() async throws { try await Task.sleep(for: .milliseconds(20)) }

    func picture() throws -> DrawnIsland.Picture { try island.picture() }

    /// The words and the page buttons beside the notch.
    nonisolated static let header = 0..<22
    /// Under the header, as far down as the shortest page goes.
    nonisolated static let bodies = 36..<100

    /// Where the island differs from these pages at rest, moved right by so many points, with black where
    /// there is no page. Nil when it does not.
    func stray(_ pages: [(rest: Rest, movedBy: Double)], rows: Range<Int> = bodies) throws -> CGRect? {
        let drawn = try picture()
        // Not the outline's own soft edge, nor what its round corners cut off.
        let outline = controller.state.geometry, radius = outline.bottomRadius
        let half = outline.width / 2 - 1
        var stray = CGRect.null
        for x in stride(from: -half.rounded(.down), to: half, by: 1) {
            let inCorner = max(0, abs(x) - (outline.width / 2 - radius))
            let bottom = outline.height - radius + (radius * radius - inCorner * inCorner).squareRoot()
            let inside = rows.clamped(to: 0..<Int(bottom) - 1)
            let page = pages.first { abs(x - $0.movedBy) < $0.rest.geometry.width / 2 - 1 }
            let rows = drawn.differs(at: x, from: page?.rest.picture, at: x - (page?.movedBy ?? 0), rows: inside)
            if let rows { stray = stray.union(CGRect(x: x, y: rows.lowerBound, width: 1, height: rows.upperBound - rows.lowerBound)) }
        }
        return stray.isNull ? nil : stray
    }
}

private extension DrawnIsland.Picture {
    /// Where the green cover shows, against its own middle: its edge is a little dimmer all through its fade.
    /// Nil until it is half faded in, as the page before it can still show over it.
    func cover() -> ClosedRange<Double>? {
        let row = stride(from: -200.0, to: 200, by: 1 / scale).map { (x: $0, green: green(x: $0, y: 90)) }
        let most = row.map(\.green).max()!
        guard most > 65 else { return nil }
        let cover = row.filter { $0.green > most / 2 }
        return cover.first!.x ... cover.last!.x
    }

    /// How red it is where the timer's orange ring shows and the cover does not reach.
    func ring() -> Int {
        Int(rep.bitmapData![Int(90 * scale) * rep.bytesPerRow + (rep.pixelsWide / 2 + Int(-138 * scale)) * 4])
    }

    /// The rows in which the column at `x` differs from the one at `other` in `picture`, or from black.
    func differs(at x: Double, from picture: Self?, at other: Double, rows: Range<Int>) -> ClosedRange<Double>? {
        func column(_ x: Double) -> Int { (rep.pixelsWide / 2 + Int((x * scale).rounded())) * 4 }
        var mine = rep.bitmapData! + rows.lowerBound * Int(scale) * rep.bytesPerRow + column(x)
        var theirs = picture.map { $0.rep.bitmapData! + rows.lowerBound * Int(scale) * rep.bytesPerRow + column(other) }
        var first: Int?, last = 0
        for row in rows.lowerBound * Int(scale)..<rows.upperBound * Int(scale) {
            for channel in 0..<3 where abs(Int(mine[channel]) - Int(theirs?[channel] ?? 0)) > 24 {
                if first == nil { first = row }
                last = row
            }
            mine += rep.bytesPerRow
            theirs = theirs.map { $0 + rep.bytesPerRow }
        }
        return first.map { Double($0) / scale ... Double(last + 1) / scale }
    }
}
