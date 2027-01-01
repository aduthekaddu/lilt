import Foundation
import Testing
@testable import LiltCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)
private let foothold = Foothold(x: 20, y: 160)

/// The open island and two fingers on a trackpad. Time passes only as the fingers move or the island waits.
private struct Fingers {
    static let pageWidth = 430.0
    var model = IslandModel(behavior: IslandBehavior(haptics: false))
    private(set) var timers: [TimerSlot: (token: TimerToken, due: Date)] = [:]
    private(set) var now = t0
    /// Where the page would be drawn when the fingers come down.
    var drawn = 0.0

    /// The pages in order: Now Playing, a timer, a script and Home, open on the one at `index`.
    init(on index: Int = 0, pointerInside: Bool = true) {
        for activity in Self.activities { send(.upsert(activity, alert: false)) }
        if pointerInside { send(.pointerEntered) }
        send(.command(.expand))
        send(.selectPage(model.pages[index]))
    }

    static let activities = [
        Activity(id: "music", source: "test", priority: .urgent,
                 content: .nowPlaying(NowPlayingContent(title: "Notch", artist: "Lilt", isPlaying: true, elapsed: 0, elapsedAnchor: t0)), startedAt: t0),
        Activity(id: "tea", source: "test", priority: .active,
                 content: .timer(TimerContent(label: "Tea", duration: 600, endsAt: t0.addingTimeInterval(600))), startedAt: t0),
        Activity(id: "build", source: "test", priority: .ambient,
                 content: .generic(GenericContent(title: "Building", symbol: "hammer")), startedAt: t0),
    ]

    /// The place of the page the island is on.
    var index: Int? { model.expansion.page.flatMap(model.pages.firstIndex(of:)) }
    var offset: Double { model.pageSlide?.offset ?? 0 }
    var glide: PageSwipe.Glide? {
        if case .settling(let settle) = model.pageSwipe { return settle.glide }
        return nil
    }

    mutating func send(_ event: IslandEvent) {
        for effect in model.reduce(event, now: now) {
            switch effect {
            case .schedule(let token, let delay): timers[token.slot] = (token, now.addingTimeInterval(delay))
            case .cancel(let slot): timers[slot] = nil
            default: break
            }
        }
    }

    /// Lets time pass and fires the timers that fall due, in order.
    mutating func wait(_ seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = timers.values.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
            now = max(now, next.due)
            timers[next.token.slot] = nil
            send(.timerFired(next.token))
        }
        now = end
    }

    private var time: TimeInterval { now.timeIntervalSince(t0) }

    mutating func down() { send(.pageSwipe(.began(drawn: drawn, distance: Self.pageWidth, at: time))) }

    /// Moves by so many points in `seconds`, in steps of 10 ms.
    mutating func move(_ x: Double, _ y: Double = 0, in seconds: TimeInterval) {
        let steps = max(1, Int((seconds / 0.01).rounded()))
        for _ in 0..<steps {
            wait(seconds / Double(steps))
            send(.pageSwipe(.moved(x: x / Double(steps), y: y / Double(steps), at: time)))
        }
    }

    mutating func lift(after pause: TimeInterval = 0.01) {
        wait(pause)
        send(.pageSwipe(.lifted(at: time)))
    }

    mutating func swipe(_ x: Double, _ y: Double = 0, in seconds: TimeInterval) {
        down()
        move(x, y, in: seconds)
        lift()
    }

    /// Nothing is slid, held or waiting, and the page on screen is one there is.
    func expectAtRest(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(model.pageSwipe == .idle, sourceLocation: sourceLocation)
        #expect(model.pageSlide == nil, sourceLocation: sourceLocation)
        #expect(timers[.pageSwipe] == nil, sourceLocation: sourceLocation)
        #expect(!model.isExpanded || model.isDragging || index != nil, sourceLocation: sourceLocation)
    }
}

@Suite("Swiping between pages")
struct PageSwipeTests {
    // MARK: - One page per gesture

    @Test(arguments: [(-170.0, 2), (170, 0)])
    func aSlowDragPastAThirdTurnsOnePage(distance: Double, page: Int) {
        var fingers = Fingers(on: 1)
        fingers.swipe(distance, in: 1.2)
        #expect(fingers.index == page)
        fingers.wait(1)
        #expect(fingers.index == page)
        fingers.expectAtRest()
    }

    @Test(arguments: [(-60.0, 2), (60, 0)])
    func aFlickTurnsOnePage(distance: Double, page: Int) {
        var fingers = Fingers(on: 1)
        fingers.swipe(distance, in: 0.08)
        #expect(fingers.index == page)
        fingers.wait(1)
        fingers.expectAtRest()
    }

    @Test func twoSideBySideAreInThePlaceOfTheFirstAndSlideAwayTogether() throws {
        var fingers = Fingers()
        fingers.send(.toggleDuo)
        let duo = ExpandedPage.duo("music", "tea")
        try #require(fingers.model.expansion.page == duo)

        fingers.down()
        fingers.move(-200, in: 0.3)
        #expect(fingers.model.pageSlide?.beside.first { $0.place == 1 }?.page == .activity("tea"))
        fingers.lift()
        #expect(fingers.model.expansion.page == .activity("tea"))
        let left = try #require(fingers.model.pageSlide?.beside.first { $0.place == -1 })
        #expect(left.page == duo && left.activity?.id == "music" && left.secondary?.id == "tea")

        // Caught on the way, they come back.
        fingers.drawn = fingers.offset
        fingers.swipe(200, in: 0.1)
        #expect(fingers.model.expansion.page == duo)
        fingers.wait(1)
        #expect(fingers.model.pageSwipe == .idle && fingers.model.isDuo)
    }

    @Test func aDragAcrossSeveralPagesTurnsOne() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-1_500, in: 0.5)
        #expect(fingers.index == 1)
        // Movement that is still reported afterwards, as momentum is, belongs to no gesture.
        fingers.move(-900, in: 0.5)
        fingers.wait(1)
        #expect(fingers.index == 1)
        fingers.expectAtRest()
    }

    /// The page has no way left to go when the fingers lift, at any speed. It is turned all the same.
    @Test(arguments: [(-440.0, 0.2, 2), (440, 0.2, 0), (-440, 2, 2)])
    func aPageDraggedExactlyIntoItsPlaceIsTurned(distance: Double, seconds: TimeInterval, page: Int) throws {
        var fingers = Fingers(on: 1)
        fingers.swipe(distance, in: seconds)
        #expect(fingers.index == page)
        // It stands still: a glide would throw it out of its place and back.
        let glide = try #require(fingers.glide)
        for time in stride(from: 0, through: 0.5, by: 0.02) { #expect(abs(glide.offset(at: time)) < 0.001) }
        fingers.wait(1)
        #expect(fingers.index == page)
        fingers.expectAtRest()
    }

    @Test(arguments: [-140.0, 140])
    func aSlowDragShortOfAThirdGoesBack(distance: Double) {
        var fingers = Fingers(on: 1)
        fingers.swipe(distance, in: 1)
        #expect(fingers.index == 1)
        #expect(fingers.glide != nil)
        fingers.wait(1)
        #expect(fingers.index == 1)
        fingers.expectAtRest()
    }

    @Test func aPageFlickedBackStays() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-300, in: 0.5)
        fingers.move(80, in: 0.08)
        fingers.lift()
        #expect(fingers.index == 1)
    }

    /// Fingers that stop before they lift are judged by how far they pulled the page.
    @Test func aFastDragThatStopsShortOfAThirdGoesBack() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-120, in: 0.1)
        fingers.lift(after: 0.3)
        #expect(fingers.index == 1)
    }

    @Test func eachOfTwoQuickFlicksTurnsAPage() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-90, in: 0.08)
        #expect(fingers.index == 1)
        fingers.wait(0.12)
        fingers.drawn = fingers.glide!.offset(at: 0.12)
        #expect(fingers.drawn > 0.3)
        fingers.swipe(-60, in: 0.06)
        #expect(fingers.index == 2)
        fingers.wait(1)
        fingers.expectAtRest()
    }

    @Test func theFrontPageIsRememberedAsIfItsButtonWasPressed() {
        var fingers = Fingers(on: 1)
        fingers.swipe(-60, in: 0.08)
        fingers.send(.command(.collapse))
        fingers.send(.command(.expand))
        #expect(fingers.index == 2)
    }

    // MARK: - Following the fingers

    @Test func thePageFollowsTheFingersOneToOneOnceTheyHaveGoneSideways() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-8, in: 0.05)
        #expect(fingers.model.pageSlide == nil)
        fingers.move(-12, in: 0.05)
        let begun = fingers.offset
        // It starts from its place, not from where the fingers have got to.
        #expect(begun <= 0 && begun > -12 / Fingers.pageWidth)
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [fingers.model.pages[2]])
        fingers.move(-100, in: 0.3)
        #expect(abs(fingers.offset - begun + 100 / Fingers.pageWidth) < 1e-9)
        fingers.move(200, in: 0.3)
        #expect(abs(fingers.offset - begun - 100 / Fingers.pageWidth) < 1e-9)
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [fingers.model.pages[0]])
    }

    @Test(arguments: [(0, 1.0), (3, -1.0)])
    func pastTheLastPageItResistsAndComesBack(index: Int, direction: Double) throws {
        var fingers = Fingers(on: index)
        fingers.down()
        fingers.move(direction * 110, in: 0.3)
        let near = fingers.offset * direction
        #expect(near > 0 && near < 100 / Fingers.pageWidth)
        // There is no page to show, so nothing but the offset has changed.
        #expect(fingers.model.pageSlide?.beside.isEmpty == true)
        fingers.move(direction * 2_000, in: 0.3)
        #expect(fingers.offset * direction > near && fingers.offset * direction < 1)
        fingers.lift()
        #expect(fingers.index == index)
        #expect(try #require(fingers.glide).offset * direction > near)
        fingers.wait(1)
        fingers.expectAtRest()
    }

    /// One gesture turns one page, so past the next page it resists too. The page after that comes into
    /// view there, not an empty strip.
    @Test(arguments: [(1, -1.0, 2, 3), (2, 1.0, 1, 0)])
    func pastTheNextPageTheOneAfterItComesIntoView(index: Int, direction: Double, next: Int, after: Int) throws {
        var fingers = Fingers(on: index)
        fingers.down()
        fingers.move(direction * 600, in: 0.5)
        #expect(abs(fingers.offset) > 1 && abs(fingers.offset) < 1.5)
        let pages = fingers.model.pages
        #expect(Set(try #require(fingers.model.pageSlide).beside.map(\.page)) == [pages[next], pages[after]])
        fingers.lift()
        #expect(fingers.index == next)
        // It is still there while the page glides back to its place.
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [pages[after]])
        fingers.wait(1)
        fingers.expectAtRest()
    }

    /// Fingers that catch a settling page take it from where it is drawn.
    @Test func caughtFingersHoldThePageWhereItIsDrawn() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-170, in: 1.2)
        fingers.wait(0.1)
        fingers.drawn = 0.45
        fingers.down()
        #expect(abs(fingers.offset - 0.45) < 1e-9)
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [fingers.model.pages[0]])
        // Lifted again without a movement, it goes on to where it was going.
        fingers.lift()
        #expect(fingers.index == 1)
        #expect(fingers.glide?.offset == 0.45)
    }

    /// How far a caught page is pulled counts from its place, not from where the fingers came down.
    /// Fingers that pull it on turn it, and fingers that push it back or throw it back do not.
    @Test(arguments: [(-20.0, 0.4, 2), (20, 0.4, 1), (-20, 0.03, 2)])
    func aCaughtPageTurnsWhenItIsPulledPastAThird(distance: Double, seconds: TimeInterval, page: Int) {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-300, in: 0.5)
        fingers.move(60, in: 0.08)
        fingers.lift()
        #expect(fingers.index == 1)
        fingers.wait(0.05)
        fingers.drawn = -0.5
        fingers.down()
        fingers.move(distance, in: seconds)
        fingers.lift(after: seconds > 0.1 ? 0.2 : 0.01)
        #expect(fingers.index == page)
        fingers.wait(1)
        fingers.expectAtRest()
    }

    @Test func aCaughtPageThrownBackAfterAShortPullStays() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-300, in: 0.5)
        fingers.move(60, in: 0.08)
        fingers.lift()
        fingers.wait(0.05)
        fingers.drawn = -0.5
        fingers.down()
        fingers.move(-28, in: 0.3)
        fingers.wait(0.2)
        fingers.move(20, in: 0.02)
        fingers.lift()
        #expect(fingers.index == 1)
    }

    /// The same for a page caught on its way back from past the end, where it moves less than the fingers.
    @Test func aCaughtRubberBandDoesNotJump() {
        var fingers = Fingers(on: 0)
        fingers.swipe(200, in: 0.6)
        fingers.wait(0.05)
        fingers.drawn = 0.15
        fingers.down()
        #expect(abs(fingers.offset - 0.15) < 1e-9)
    }

    // MARK: - Letting go

    /// The page goes on at the fingers' speed, whichever page is then in front.
    @Test(arguments: [(-170.0, 1.2), (-60, 0.08), (-140, 1), (100, 0.6)])
    func thePageGoesOnAtTheFingersSpeed(distance: Double, seconds: TimeInterval) throws {
        var fingers = Fingers(on: 1)
        fingers.swipe(distance, in: seconds)
        let glide = try #require(fingers.glide)
        let speed = distance / Fingers.pageWidth / seconds
        #expect(abs(glide.velocity - speed) < abs(speed) * 0.01)
        let frame = 1.0 / 120
        #expect(abs((glide.offset(at: frame) - glide.offset(at: 0)) / frame - speed) < 0.3)
    }

    /// Issue #25: a page dragged slowly and let go must not be thrown ahead of the fingers. It may
    /// speed up, but by no more than a little from frame to frame.
    @Test func aSlowlyDraggedPageSpeedsUpGently() throws {
        var fingers = Fingers(on: 1)
        fingers.swipe(-200, in: 0.8)
        let glide = try #require(fingers.glide)
        let frame = 1.0 / 60
        let steps = (0..<30).map { (glide.offset(at: Double($0) * frame) - glide.offset(at: Double($0 + 1) * frame)) * Fingers.pageWidth }
        let dragged = 250 * frame
        #expect(steps[0] > dragged && steps[0] < 1.5 * dragged)
        for (step, next) in zip(steps, steps.dropFirst()) { #expect(next - step < 3) }
    }

    @Test(arguments: [(0.65, -0.5), (0.65, -4), (0.9, -12), (-0.7, 3), (0.2, 0), (-0.1, -2), (0.002, -3)])
    func aGlideLandsOnItsPlaceAndNeverPassesIt(offset: Double, velocity: Double) {
        let glide = PageSwipe.Glide(offset: offset, velocity: velocity)
        #expect(glide.duration <= 0.4)
        #expect(abs(glide.offset(at: 0) - offset) < 1e-12)
        #expect(glide.offset(at: glide.duration) == 0)
        for step in 0...100 {
            let place = glide.offset(at: glide.duration * Double(step) / 100)
            #expect(place * offset >= -1e-12)
        }
        // It arrives standing still.
        let end = glide.duration * 0.999
        #expect(abs(glide.offset(at: end)) / (glide.duration - end) < 0.1)
    }

    // MARK: - Other gestures

    @Test(arguments: [(30.0, 30.0), (-30, 25), (10, -40), (0, 60)])
    func aGestureThatDoesNotStartSidewaysMovesNoPage(x: Double, y: Double) {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(x, y, in: 0.1)
        // Not even when it goes sideways afterwards.
        fingers.move(-300, in: 0.2)
        #expect(fingers.model.pageSlide == nil)
        fingers.lift()
        #expect(fingers.index == 1)
        fingers.expectAtRest()
    }

    @Test func aSwipeUpClosesTheIslandUnlessTheFingersAreSlidingAPage() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-60, in: 0.1)
        fingers.send(.swipe(.up))
        #expect(fingers.model.isExpanded)
        fingers.lift()
        fingers.wait(1)
        fingers.down()
        fingers.move(0, -30, in: 0.1)
        fingers.send(.swipe(.up))
        #expect(!fingers.model.isExpanded)
        fingers.expectAtRest()
    }

    @Test func theClosedIslandIgnoresTheFingers() {
        var fingers = Fingers(on: 1)
        fingers.send(.command(.collapse))
        let closed = fingers.model
        fingers.swipe(-300, in: 0.2)
        #expect(fingers.model == closed)
    }

    /// A gesture that began on the closed island stays that one's, though it opened it.
    @Test func theGestureThatOpenedTheIslandMovesNoPage() {
        var fingers = Fingers(on: 1)
        fingers.send(.command(.collapse))
        fingers.down()
        fingers.send(.swipe(.down))
        fingers.move(-300, in: 0.2)
        fingers.lift()
        #expect(fingers.index == 1)
        fingers.expectAtRest()
    }

    // MARK: - Staying out of the way

    @Test(arguments: [
        [IslandEvent.menuTracking(true)],
        [.dragEntered],
        [.setBehavior(IslandBehavior(haptics: false, swipeBetweenPages: false))],
    ])
    func whatNeedsThePageKeepsIt(events: [IslandEvent]) {
        var fingers = Fingers(on: 1)
        for event in events { fingers.send(event) }
        let page = fingers.model.expansion.page
        fingers.swipe(-300, in: 0.2)
        #expect(fingers.model.expansion.page == page)
        fingers.expectAtRest()
        // Beginning in the middle of a swipe, it takes the page from the fingers.
        fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-200, in: 0.2)
        for event in events { fingers.send(event) }
        #expect(!fingers.model.pageSwipe.isHeld)
        fingers.move(-200, in: 0.2)
        fingers.lift()
        fingers.wait(1)
        #expect(fingers.model.expansion.page == page)
        fingers.expectAtRest()
    }

    /// A page button leaves a page that is being typed on, and keeps what was typed. So do two fingers.
    @Test func typingDoesNotHoldThePage() {
        var fingers = Fingers(on: 1)
        fingers.send(.editing(true))
        fingers.swipe(-300, in: 0.2)
        #expect(fingers.index == 2)
        #expect(!fingers.model.isEditing)
        fingers.wait(1)
        fingers.expectAtRest()
        // Back on it nothing has the cursor until it is clicked again.
        fingers.swipe(300, in: 0.2)
        #expect(fingers.index == 1)
        #expect(!fingers.model.isEditing)
    }

    /// The cursor stays in the text when the page stays.
    @Test func aSwipeThatTurnsNoPageLeavesTheTyping() {
        var fingers = Fingers(on: 1)
        fingers.send(.editing(true))
        fingers.swipe(-40, in: 0.6)
        #expect(fingers.index == 1)
        #expect(fingers.model.isEditing)
    }

    @Test func theVerticalSwipesSettingLeavesThePagesAlone() {
        var fingers = Fingers(on: 1)
        fingers.send(.setBehavior(IslandBehavior(haptics: false, swipeGestures: false)))
        fingers.swipe(-300, in: 0.2)
        #expect(fingers.index == 2)
    }

    @Test func aHUDOverTheOpenIslandDoesNotStopThePage() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-100, in: 0.2)
        let offset = fingers.offset
        fingers.send(.hud(HUDState(kind: .volume, level: 0.5)))
        #expect(fingers.offset == offset)
        fingers.move(-100, in: 0.2)
        fingers.lift()
        #expect(fingers.index == 2)
        #expect(fingers.model.hud != nil)
    }

    /// Swiping past a question answers nothing. It stays, on the page next door.
    @Test func aQuestionKeepsWaitingWhenItsPageIsSwipedAway() {
        var fingers = Fingers(on: 1)
        fingers.send(.upsert(QuestionFixture.question, alert: true))
        fingers.send(.selectPage(.activity(QuestionFixture.question.id)))
        let index = fingers.index!
        #expect(index == fingers.model.pages.count - 1)
        fingers.swipe(300, in: 0.2)
        #expect(fingers.index == index - 1)
        #expect(fingers.model.activities[QuestionFixture.question.id] == QuestionFixture.question)
        fingers.wait(1)
        fingers.swipe(-300, in: 0.2)
        #expect(fingers.model.expansion.page == .activity(QuestionFixture.question.id))
    }

    // MARK: - Holding the island open

    @Test func theIslandStaysOpenWhileTheFingersAreDownAndClosesAfterwards() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-60, in: 0.2)
        fingers.send(.pointerExited)
        for _ in 0..<5 {
            fingers.wait(1)
            fingers.move(-5, in: 0.1)
        }
        #expect(fingers.model.isExpanded)
        // The page first gets to its place, and then the pointer has been away as long as always.
        fingers.lift()
        fingers.wait(0.6)
        #expect(fingers.model.isExpanded)
        fingers.expectAtRest()
        fingers.wait(0.5)
        #expect(!fingers.model.isExpanded)
    }

    /// The page swiped in can be smaller and end short of a pointer that lay still.
    @Test func aPointerOnItsFootholdIsOnTheIslandAndGetsTimeToComeToThePage() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-60, in: 0.08)
        fingers.send(.pointerOnFoothold(foothold))
        fingers.wait(10)
        fingers.swipe(-60, in: 0.08)
        fingers.wait(10)
        #expect(fingers.index == 2)
        fingers.send(.pointerExited)
        fingers.wait(2)
        fingers.send(.pointerEntered)
        fingers.wait(10)
        #expect(fingers.model.isExpanded)
        // From the page it closes the island as always.
        fingers.send(.pointerExited)
        fingers.wait(0.5)
        #expect(!fingers.model.isExpanded)
    }

    @Test func aPointerThatLeavesItsFootholdForElsewhereClosesTheIsland() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-60, in: 0.08)
        fingers.send(.pointerOnFoothold(foothold))
        fingers.send(.pointerExited)
        fingers.wait(2.7)
        #expect(fingers.model.isExpanded)
        fingers.wait(0.2)
        #expect(!fingers.model.isExpanded)
    }

    /// The pointer that leaves a page it was on has moved, also while that page is still gliding.
    @Test func aPointerThatLeavesASettlingPageClosesTheIslandAsAlways() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-60, in: 0.08)
        fingers.send(.pointerExited)
        fingers.wait(0.5)
        #expect(!fingers.model.isExpanded)
    }

    /// Two fingers leave a foothold and nothing else does, so whatever else changes the page takes it along.
    @Test(arguments: [IslandEvent.selectPage(.home), .end("tea"), .dragEntered, .command(.collapse), .clickedOutside, .escape, .suppress(.noDisplay, true)])
    func aFootholdGoesWithThePageTheSwipeTurnedTo(event: IslandEvent) {
        for isSettling in [true, false] {
            var fingers = Fingers(on: 0)
            fingers.swipe(-60, in: 0.08)
            fingers.send(.pointerOnFoothold(foothold))
            if !isSettling { fingers.wait(1) }
            fingers.send(.end("build"))
            #expect(fingers.model.pointer == .onFoothold(foothold))
            fingers.send(event)
            #expect(fingers.model.pointer == .inside)
            // Reported late, after the page has changed.
            fingers.send(.pointerOnFoothold(foothold))
            #expect(fingers.model.pointer == .inside)
        }
    }

    /// macOS can lose the end of a gesture. The page then goes back by itself.
    @Test func fingersThatFallSilentLoseTheirHold() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-200, in: 0.2)
        fingers.send(.pointerExited)
        fingers.wait(2.9)
        #expect(fingers.model.pageSwipe.isHeld)
        fingers.wait(0.6)
        #expect(fingers.index == 1)
        fingers.expectAtRest()
        #expect(fingers.model.isExpanded)
        fingers.wait(0.5)
        #expect(!fingers.model.isExpanded)
    }

    @Test(arguments: [
        IslandEvent.command(.collapse), .clickedOutside, .escape, .clicked, .shortcut, .suppress(.userHidden, true), .suppress(.noDisplay, true),
    ])
    func closingOrHidingTheIslandEndsTheSwipe(event: IslandEvent) {
        for lifted in [false, true] {
            var fingers = Fingers(on: 1)
            fingers.down()
            fingers.move(-200, in: 0.2)
            if lifted { fingers.lift() }
            fingers.send(event)
            #expect(!fingers.model.isExpanded)
            fingers.expectAtRest()
            fingers.move(-200, in: 0.2)
            fingers.lift()
            #expect(!fingers.model.isExpanded)
            fingers.expectAtRest()
        }
    }

    @Test func aCancelledGestureGoesBack() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-300, in: 0.2)
        fingers.send(.pageSwipe(.cancelled))
        #expect(fingers.index == 1)
        fingers.wait(1)
        fingers.expectAtRest()
    }

    // MARK: - Pages that come and go

    @Test func theFrontPageEndingInTheMiddleEndsTheSwipe() {
        for lifted in [false, true] {
            var fingers = Fingers(on: 2)
            fingers.send(.pointerExited)
            fingers.send(.pointerEntered)
            fingers.down()
            fingers.move(100, in: 0.5)
            fingers.send(.pointerExited)
            if lifted { fingers.lift() }
            fingers.send(.end("build"))
            fingers.expectAtRest()
            #expect(fingers.model.isExpanded)
            // The pointer left while the fingers held the island open.
            fingers.wait(4)
            #expect(!fingers.model.isExpanded)
        }
    }

    @Test func thePageBeingPulledInEndingSendsTheFrontPageBack() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-200, in: 0.5)
        let offset = fingers.offset
        fingers.send(.end("build"))
        // From where it is: it does not jump.
        #expect(fingers.glide?.offset == offset)
        #expect(fingers.model.pageSlide?.beside.isEmpty == true)
        fingers.wait(1)
        #expect(fingers.model.expansion.page == .activity("tea"))
        fingers.expectAtRest()
    }

    /// The page after next only shows because the next one is past its place. The swipe is not about it.
    @Test func thePageAfterNextEndingWhileItShowsChangesNothingElse() {
        var fingers = Fingers(on: 2)
        fingers.down()
        fingers.move(600, in: 0.5)
        let offset = fingers.offset
        #expect(offset > 1)
        fingers.send(.end("music"))
        #expect(fingers.offset == offset)
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [.activity("tea")])
        fingers.lift()
        #expect(fingers.model.expansion.page == .activity("tea"))
        fingers.wait(1)
        fingers.expectAtRest()
    }

    @Test func anotherPageEndingChangesNothing() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-200, in: 0.5)
        let offset = fingers.offset
        fingers.send(.end("music"))
        #expect(fingers.offset == offset)
        fingers.lift()
        #expect(fingers.model.expansion.page == .activity("build"))
    }

    /// An activity that alerts can move to another place in the middle of a swipe.
    @Test func theOrderOfThePagesHoldsForTheWholeGesture() {
        var fingers = Fingers(on: 1)
        fingers.down()
        fingers.move(-200, in: 0.5)
        var build = Fingers.activities[2]
        build.priority = .urgent
        fingers.send(.upsert(build, alert: false))
        #expect(fingers.model.pageSlide?.beside.map(\.page) == [.activity("build")])
        fingers.lift()
        #expect(fingers.model.expansion.page == .activity("build"))
    }

    @Test func aPageButtonPressedWhileThePagesSettleWins() {
        var fingers = Fingers(on: 0)
        fingers.swipe(-60, in: 0.08)
        fingers.send(.selectPage(.home))
        #expect(fingers.model.expansion.page == .home)
        fingers.expectAtRest()
    }

    // MARK: - The outline

    @Test func theOutlineGoesFromOnePagesShapeToTheNext() throws {
        let layout = IslandLayout(notch: notch)
        var fingers = Fingers(on: 0)
        let music = layout.geometry(for: fingers.model.presentation)
        fingers.send(.selectPage(.activity("tea")))
        let timer = layout.geometry(for: fingers.model.presentation)
        try #require(music.width != timer.width && music.height != timer.height)
        fingers.down()
        fingers.move(10, in: 0.1)
        fingers.move(Fingers.pageWidth / 4, in: 0.3)
        let shape = layout.geometry(for: fingers.model.presentation, sliding: try #require(fingers.model.pageSlide))
        #expect(abs(shape.width - (timer.width + (music.width - timer.width) / 4)) < 1e-6)
        #expect(abs(shape.height - (timer.height + (music.height - timer.height) / 4)) < 1e-6)
        fingers.lift()
        fingers.send(.selectPage(.activity("music")))
        fingers.down()
        fingers.move(200, in: 0.3)
        // Past the first page there is nothing to change to.
        #expect(layout.geometry(for: fingers.model.presentation, sliding: try #require(fingers.model.pageSlide)) == music)
    }

    @Test func theIslandAtRestHasTheFootholdThePointerIsOn() {
        let layout = IslandLayout(notch: notch)
        var fingers = Fingers(on: 0)
        func resting() -> IslandGeometry { layout.restingGeometry(for: fingers.model) }
        #expect(resting() == layout.geometry(for: fingers.model.presentation))
        fingers.swipe(-60, in: 0.08)
        fingers.send(.pointerOnFoothold(foothold))
        for _ in 0..<2 {
            #expect(resting().foothold == foothold)
            #expect(resting().height == layout.geometry(for: fingers.model.presentation).height)
            fingers.wait(1)
        }
        fingers.send(.pointerEntered)
        #expect(resting() == layout.geometry(for: fingers.model.presentation))
    }

    /// As macOS counts a pointer in an area, or it could rest on an edge where nobody hears it leave.
    @Test func aFootholdIsItsSizeAroundThePointer() {
        let foothold = Foothold(x: 100, y: 150)
        for (x, y) in [(100.0, 150.0), (88, 138), (111.5, 161.5)] { #expect(foothold.contains(x: x, y: y), "\(x), \(y)") }
        for (x, y) in [(112.0, 150.0), (100, 162), (87.5, 150), (100, 137.5)] { #expect(!foothold.contains(x: x, y: y), "\(x), \(y)") }
    }

    @Test(arguments: OpenSize.allCases)
    func aPageInItsPlaceHidesTheOnesBesideIt(size: OpenSize) {
        let distance = IslandLayout.pageDistance(notch: notch, openSize: size)
        for one in IslandLayout.templates {
            for other in IslandLayout.templates {
                let widths = IslandLayout.expandedSize(for: one, notch: notch, openSize: size).width
                    + IslandLayout.expandedSize(for: other, notch: notch, openSize: size).width
                #expect(distance >= widths / 2)
            }
        }
    }
}

private enum QuestionFixture {
    static let question = Activity(id: "ask", source: "question", priority: .urgent,
                                   content: .generic(GenericContent(title: "Deploy?", symbol: "questionmark",
                                                                    actions: [ActivityAction(id: "0", title: "Yes", symbol: nil), ActivityAction(id: "1", title: "No", symbol: nil)])),
                                   startedAt: t0, holdsPeek: true)
}
