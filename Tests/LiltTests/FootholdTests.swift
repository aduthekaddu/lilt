import AppKit
import LiltCore
import Testing
@testable import Lilt

/// The pointer lies low on the page, or far to its side, and a swipe turns to a page that ends short of it.
@MainActor
@Suite("Swiping past the end of the page")
struct FootholdTests {
    @Test(arguments: LowPointer.Place.allCases, [false, true])
    func everySwipeReachesTheIslandWhileThePointerLiesStill(place: LowPointer.Place, reduceMotion: Bool) async throws {
        let rig = try await LowPointer(at: place, reduceMotion: reduceMotion)
        defer { rig.close() }
        let turns: [(x: Int32, page: ExpandedPage)] = [(-20, .activity("tea")), (-20, .home), (20, .activity("tea")), (20, .activity("music"))]
        for (x, page) in turns {
            try #require(await rig.swipe(x: x), "the swipe to \(page) went to the app underneath")
            #expect(rig.controller.model.expansion.page == page)
            await rig.settle()
        }
        // Back on the page it lay on at first.
        #expect(rig.controller.model.isExpanded && rig.controller.model.pointer == .inside)
    }

    /// Also while the outline is still on its way back to the pointer.
    @Test(arguments: [false, true])
    func swipesInARowReachTheIslandBeforeThePagesHaveSettled(reduceMotion: Bool) async throws {
        let rig = try await LowPointer(at: .below, reduceMotion: reduceMotion)
        defer { rig.close() }
        for x in [-20, 20, -20, -20, 20] as [Int32] {
            try #require(await rig.swipe(x: x))
        }
        #expect(rig.controller.model.expansion.page == .activity("tea"))
    }

    /// A busy Mac draws its frames late. By the clock the swipe is over then, but its outline has yet to come back.
    @Test(arguments: LowPointer.Place.allCases, [false, true])
    func theNextSwipeReachesTheIslandWhenTheFramesComeLate(place: LowPointer.Place, reduceMotion: Bool) async throws {
        let rig = try await LowPointer(at: place, reduceMotion: reduceMotion)
        defer { rig.close() }
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        // Back to the page that reaches the pointer, with the swipe's time up before its first frame.
        var timers: [DispatchWorkItem] = []
        rig.controller.after = { _, work in timers.append(work) }
        try #require(await rig.swipe(x: 20))
        timers.forEach { $0.perform() }
        try #require(rig.controller.model.pageSwipe == .idle && rig.controller.model.expansion.page == .activity("music"))
        #expect(rig.isOnFoothold == rig.controller.isShapeMoving)
        #expect(try await rig.hasPixel)
        await rig.settle()
        #expect(rig.controller.model.pointer == .inside)
        #expect(try await rig.hasPixel)
    }

    /// A page thrown back takes a moment to reach the pointer again.
    @Test func theSwipeAfterOneThatTurnedNoPageReachesTheIsland() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        try #require(await rig.swipe(x: -30, back: 4))
        #expect(rig.controller.model.expansion.page == .activity("music"))
        try #require(await rig.swipe(x: -20))
        #expect(rig.controller.model.expansion.page == .activity("tea"))
    }

    /// Fingers that land on a trackpad move the pointer a little. That must not matter at the page's edge either.
    @Test(arguments: [-1.0, 1, 12, 20], [-2.0, 2])
    func aPointerThatMovesAPointOrTwoIsStillOnTheIsland(belowThePage: Double, by step: Double) async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        let y = rig.height(of: .timer) + belowThePage
        rig.cross(toX: 0, y: y)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        for offset in [step, 0, step] {
            rig.cross(toX: offset, y: y + offset)
            #expect(try await rig.hasPixel)
        }
        #expect(rig.controller.model.timers[.collapse] == nil)
        try #require(await rig.swipe(x: -20))
        #expect(rig.controller.model.expansion.page == .home)
    }

    /// The page swiped back reaches the place the pointer had when it got its foothold, but no longer the pointer.
    @Test(arguments: LowPointer.Place.allCases, [false, true])
    func aPointerThatMovedOffAPageThatReachedItKeepsTheSwipe(place: LowPointer.Place, whileItSettles: Bool) async throws {
        let rig = try await LowPointer(at: place)
        defer { rig.close() }
        let edge = (x: rig.width(of: .nowPlaying) / 2, y: rig.height(of: .nowPlaying))
        func cross(beyondThePage distance: Double) {
            place == .below ? rig.cross(toX: 0, y: edge.y + distance) : rig.cross(toX: edge.x + distance, y: 80)
        }
        cross(beyondThePage: -4)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        if !whileItSettles { cross(beyondThePage: 2) }
        try #require(await rig.swipe(x: 20))
        if whileItSettles { cross(beyondThePage: 2) }
        await rig.settle()
        #expect(rig.controller.model.expansion.page == .activity("music"))
        #expect(rig.controller.model.timers[.collapse] == nil)
        try #require(await rig.swipe(x: -20), "the swipe went to the app underneath")
        #expect(rig.controller.model.expansion.page == .activity("tea"))
    }

    /// The other way round: the page would not have reached it where it lay.
    @Test func aPointerThatMovedToWhereThePageReachesItNeedsNoFoothold() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        let bottom = rig.height(of: nil)
        rig.cross(toX: 0, y: bottom + 2)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        rig.cross(toX: 0, y: bottom - 6)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        #expect(rig.controller.model.expansion.page == .home && rig.controller.model.pointer == .inside)
        rig.jump(toX: 0, y: bottom + 4)
        #expect(try await rig.isClear)
    }

    @Test(arguments: LowPointer.Place.allCases)
    func aPointerThatComesFromItToThePageKeepsTheIslandOpen(place: LowPointer.Place) async throws {
        let rig = try await LowPointer(at: place)
        defer { rig.close() }
        let start = rig.pointer
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        // Between the two it is on neither. It gets longer to come to the page than a pointer that has left it.
        var waits: [TimeInterval] = []
        rig.controller.after = { delay, _ in waits.append(delay) }
        let edge = place == .below ? (start.x, rig.height(of: .timer) + 4) : (rig.width(of: .timer) / 2 + 13, start.y + 20)
        rig.cross(toX: edge.0, y: edge.1)
        #expect(rig.controller.model.pointer == .outside)
        #expect(waits == [rig.controller.model.behavior.peekDuration] && waits[0] > rig.controller.model.behavior.collapseDelay)
        #expect(try await rig.isClear)
        rig.cross(toX: 0, y: 80)
        #expect(rig.controller.model.isExpanded && rig.controller.model.pointer == .inside)
        #expect(rig.controller.model.timers[.collapse] == nil)
        // It is not there to go back to.
        rig.cross(toX: start.x, y: start.y)
        #expect(try await rig.isClear)
    }

    /// Seen in the running app: as the pointer left its foothold, AppKit put it onto the page, at its place in the
    /// window underneath, which began 34 pt lower. It then left the page, which closes the island after 0.3 s.
    @Test func aFalseReportOnTheWayOutDoesNotShortenTheTimeToComeBack() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        let start = rig.pointer
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        var waits: [TimeInterval] = []
        rig.controller.after = { delay, _ in waits.append(delay) }
        rig.cross(toX: start.x, y: start.y + 14)
        try rig.reportEntering(atX: start.x, y: rig.height(of: .timer) - 10)
        #expect(rig.controller.model.pointer == .outside)
        rig.cross(toX: start.x, y: start.y + 40)
        #expect(rig.controller.model.isExpanded && rig.controller.model.timers[.collapse] != nil)
        #expect(waits == [rig.controller.model.behavior.peekDuration] && waits[0] > rig.controller.model.behavior.collapseDelay)
    }

    @Test(arguments: [false, true])
    func aClickOnItIsOneOutsideTheIsland(rightButton: Bool) async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        rig.host.contextMenu = NSMenu()
        rig.host.runContextMenu = { _, _, _ in Issue.record("the island's menu opened") }
        var events: [IslandEvent] = []
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        rig.controller.onEvent = { events.append($0) }
        rig.press(rightButton: rightButton)
        #expect(events.first == .clickedOutside)
        #expect(!rig.controller.model.isExpanded)
        #expect(try await rig.isClear)
    }

    /// It can overlap the page's lower edge. What the page shows there can still be pressed.
    @Test func aClickWhereItLiesOnThePageIsThePages() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        rig.cross(toX: 0, y: rig.height(of: .timer) + 3)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        #expect(rig.isPressTheHosts)
        rig.cross(toX: 0, y: rig.height(of: .timer) - 3)
        #expect(!rig.isPressTheHosts)
    }

    /// The page's top corners go out beyond its sides, to the screen's edge.
    @Test(arguments: [-1.0, 1])
    func aClickOnTheTopCornerIsThePages(side: Double) async throws {
        let rig = try await LowPointer(at: .beside)
        defer { rig.close() }
        let edge = rig.width(of: .timer) / 2
        rig.cross(toX: side * (edge + 2.5), y: 1)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        #expect(try await rig.alpha > 0.9)
        #expect(!rig.isPressTheHosts)
        // Under the corner there is only the foothold.
        rig.cross(toX: side * (edge + 2.5), y: 8)
        #expect(try await rig.alpha < 0.1)
        #expect(rig.isPressTheHosts)
    }

    /// Fingers that land and move the pointer leave it on the corner.
    @Test(arguments: [-1.0, 1])
    func aPointerThatTheTopCornerReachesNeedsNoFoothold(side: Double) async throws {
        let rig = try await LowPointer(at: .beside)
        defer { rig.close() }
        let edge = rig.width(of: .timer) / 2
        rig.cross(toX: side * (edge - 2), y: 1)
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        #expect(rig.controller.model.pointer == .inside)
        rig.jump(toX: side * (edge + 5), y: 8)
        #expect(try await rig.isClear)
    }

    @Test func twoFingersUpOnItCloseTheIsland() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        try #require(await rig.swipe(y: -10))
        #expect(!rig.controller.model.isExpanded)
        #expect(try await rig.isClear)
    }

    /// Whatever else changes or closes the page leaves the pointer off the island, as ever.
    @Test(arguments: [IslandEvent.selectPage(.home), .end("tea"), .command(.collapse), .suppress(.userHidden, true)])
    func itGoesWithThePageTheSwipeTurnedTo(event: IslandEvent) async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        rig.controller.send(.end("music"))
        #expect(try await rig.hasPixel)
        rig.controller.send(event)
        #expect(rig.controller.model.pointer == .outside)
        await rig.settle()
        #expect(try await rig.isClear)
    }

    @Test func aPageThatAButtonTurnsToLeavesNothing() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        rig.controller.send(.selectPage(.activity("tea")))
        #expect(rig.controller.model.pointer == .outside)
        await rig.settle()
        #expect(try await rig.isClear)
    }

    @Test func theOutlineReachesWhatItsRoundCornersLeave() {
        let page = IslandShape(IslandGeometry(width: 400, height: 140, topRadius: 10, bottomRadius: 32))
        for (x, y, isInside) in [(0.0, 139.0, true), (0, 140, false), (199, 70, true), (-199, 70, true), (200, 70, false), (-201, 70, false),
                                 (191, 131, true), (-191, 131, true), (196, 136, false), (-196, 136, false),
                                 (199, 5, true), (202, 0, true), (-202, 0, true), (202, 1, true), (-202, 1, true),
                                 (202, 6, false), (-202, 6, false), (211, 0, false)] {
            #expect(page.reaches(x: x, y: y) == isInside, "\(x), \(y)")
        }
        // With fingers that land and move the pointer 3 points any way.
        for (x, y, isInside) in [(0.0, 136.0, true), (0, 138, false), (196, 60, true), (-198, 60, false), (180, 110, true), (-190, 130, false),
                                 (198, 1, true), (-198, 1, true), (200, 1, false)] {
            #expect(page.reaches(Foothold(x: x, y: y)) == isInside, "\(x), \(y)")
        }
    }

    /// Black at 1 % is 3 of the 255 steps a pixel has.
    @Test func nobodySeesOrHearsIt() async throws {
        let rig = try await LowPointer(at: .below)
        defer { rig.close() }
        let start = rig.pointer
        try #require(await rig.swipe(x: -20))
        await rig.settle()
        #expect(try await rig.alpha <= 3.0 / 255)
        let screen = rig.host.mouseLocation()
        // The view with the whole page in it is as large as the window.
        for element in await SpokenElement.all(in: rig.host) where element.frame.size != rig.host.bounds.size {
            #expect(!element.frame.contains(screen))
        }
        // Nor is it larger than it has to be: an app underneath gets everything else.
        // The 1 pt sample rounds down. Leave one backing pixel beyond the rounded edge.
        let outside = Foothold.side / 2 + 1 + 1 / rig.host.window!.backingScaleFactor
        for (x, y) in [(-outside, 0.0), (outside, 0), (0, -outside), (0, outside)] {
            rig.jump(toX: start.x + x, y: start.y + y)
            #expect(try await rig.isClear)
        }
    }
}

/// The island open on Now Playing, the largest of three pages, with the pointer where the others end short of it.
@MainActor
final class LowPointer {
    enum Place: CaseIterable { case below, beside }

    private let rig: PointerRig
    private var trackpad = Trackpad(naturalScrolling: true)
    var controller: IslandController { rig.controller }
    var host: IslandHostView { rig.host }

    init(at place: Place, reduceMotion: Bool = false) async throws {
        rig = try PointerRig()
        controller.updateMotion(MotionSystem(reduceMotion: reduceMotion))
        controller.watchClicks = { _ in nil }
        host.pressedButtons = { 0 }
        for activity in SwipedIsland.activities.dropLast() { controller.send(.upsert(activity, alert: false)) }
        controller.send(.command(.expand))
        controller.send(.selectPage(.activity("music")))
        switch place {
        case .below: cross(toX: 0, y: (height(of: .nowPlaying) + max(height(of: .timer), height(of: nil))) / 2)
        case .beside: cross(toX: (width(of: .nowPlaying) + width(of: .timer)) / 4, y: 80)
        }
        try #require(controller.model.pointer == .inside)
        await settle()
        for _ in 0..<100 { if try await hasPixel { return } }
        Issue.record("the page is not drawn")
    }

    func close() { rig.close() }

    func width(of page: ActivityContent.Template?) -> Double { size(of: page).width }
    func height(of page: ActivityContent.Template?) -> Double { size(of: page).height }
    private func size(of page: ActivityContent.Template?) -> (width: Double, height: Double) {
        IslandLayout.expandedSize(for: page, notch: controller.layout.notch, openSize: controller.layout.openSize)
    }

    // Places are counted from the island's horizontal centre and top edge.
    var pointer: (x: Double, y: Double) { (rig.point.x - host.bounds.midX, host.bounds.maxY - rig.point.y) }
    private func point(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: host.bounds.midX + x, y: host.bounds.maxY - y) }
    func cross(toX x: Double, y: Double) { rig.cross(to: point(x, y)) }
    func reportEntering(atX x: Double, y: Double) throws { try rig.reportEntering(at: point(x, y)) }
    /// Without a report from AppKit.
    func jump(toX x: Double, y: Double) { rig.jump(to: point(x, y)) }
    func press(rightButton: Bool) { rig.press(rightButton: rightButton) }

    /// Two fingers swipe where the pointer is, and go `back` that many of the 12 steps before they lift. macOS
    /// gives the whole gesture to the window that has a pixel there as they begin. Returns whether that is the island's.
    func swipe(x: Int32 = 0, y: Int32 = 0, back: Int = 0) async throws -> Bool {
        guard try await hasPixel else { return false }
        let events = try trackpad.gesture(x: x, y: y, steps: 12)
        for event in events.dropLast() { host.scrolled(event) }
        // The same fingers, so they do not come down again.
        for event in try trackpad.gesture(x: -x, y: -y, steps: back).dropFirst(2) { host.scrolled(event) }
        return true
    }

    /// Waits until the page is in its place and drawn there.
    func settle() async { await until { controller.model.pageSwipe == .idle && controller.pendingWork == 0 } }

    var isOnFoothold: Bool { if case .onFoothold = controller.model.pointer { true } else { false } }

    /// Whether the island draws anything under the pointer.
    var hasPixel: Bool {
        get async throws { try await alpha > 0 }
    }

    /// Whether the island draws nothing under the pointer, once it has moved out of there.
    var isClear: Bool {
        get async throws {
            for _ in 0..<50 where try await !hasPixel { return true }
            return false
        }
    }

    /// How opaque the island is under the pointer, without its shadow, which the window server does not count.
    var alpha: Double {
        get async throws {
            let shadow = controller.state.geometry.shadow
            controller.state.geometry.shadow = 0
            defer { controller.state.geometry.shadow = shadow }
            try await Task.sleep(for: .milliseconds(30))
            host.focusTarget.layoutSubtreeIfNeeded()
            return try rig.pixel().alphaComponent
        }
    }

    /// Whether the island itself gets a press at the pointer, and not what its page shows there.
    var isPressTheHosts: Bool { host.hitTest(host.convert(rig.point, to: host.superview)) === host }
}
