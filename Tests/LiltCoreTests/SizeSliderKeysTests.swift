import Foundation
import LiltCore
import Testing

/// The keys on the page of a smaller video, which has a slider for its size under the buttons.
@Suite("The size slider from the keyboard")
struct SizeSliderKeysTests {
    private static let tab: UInt16 = 48, enter: UInt16 = 36, left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sizes = SizeChoice(MediaFacts(bytes: 72_000_000, duration: 60, width: 1920, height: 1080, frameRate: 30, videoRate: 9_000_000, audioRate: 128_000, channels: 2))!

    /// A video of 72 MB that was brought to 30 MB, or to another size.
    private func video(working: Bool = false, after: Int64 = 30_000_000) -> Activity {
        var work = FileWork(number: 1, kind: .makeSmaller, files: ["/a.mov"], phase: working ? .working(0.2) : .made(["/a-small.mp4"], summary: ""))
        work.saving = FileSaving(before: 72_000_000, after: after)
        work.sizes = sizes
        return Activity(id: work.activityID, source: FileWork.source, priority: .active, content: .files(work), startedAt: now)
    }

    /// The island as somebody uses it who opened it with the shortcut. Returns the sizes that were asked for.
    private struct Island {
        var model = IslandModel()
        var asked: [Int64] = []
        let now: Date

        init(_ activity: Activity, now: Date, behavior: IslandBehavior = IslandBehavior()) {
            self.now = now
            send(.setBehavior(behavior))
            send(.upsert(activity, alert: true))
        }

        mutating func send(_ event: IslandEvent) {
            for case .resizeFile(_, let bytes) in model.reduce(event, now: now) { asked.append(bytes) }
        }

        mutating func press(_ keys: UInt16...) {
            for key in keys { if let event = IslandKeyChord(code: key).actionEvent(on: model.selectedControl) { send(event) } }
        }
    }

    private func opened() -> Island {
        var island = Island(video(), now: now)
        island.send(.shortcut)
        return island
    }

    @Test func theKeysReachItAfterTheLastButton() {
        var island = opened()
        let buttons = island.model.pageActions.count
        #expect(buttons > 1)
        for _ in 0..<buttons { island.press(Self.tab) }
        #expect(island.model.selectedAction == island.model.pageActions.last?.id)
        island.press(Self.tab)
        #expect(island.model.selectedControl == .size(nil))
        // On to the first button, and back.
        island.press(Self.down)
        #expect(island.model.selectedAction == island.model.pageActions.first?.id)
        island.press(Self.up)
        #expect(island.model.selectedControl == .size(nil))
    }

    @Test func leftAndRightChangeTheSizeAndReturnMakesIt() throws {
        var island = opened()
        island.press(Self.up, Self.left)
        let smaller = try #require(island.model.wantedSize)
        #expect(smaller < 30_000_000 && smaller > 20_000_000)
        island.press(Self.left)
        let smallest = try #require(island.model.wantedSize)
        #expect(smallest < smaller)
        island.press(Self.right)
        #expect(try #require(island.model.wantedSize) > smallest)
        // Nothing is made on the way.
        #expect(island.asked.isEmpty)
        let wanted = try #require(island.model.wantedSize)
        island.press(Self.enter)
        #expect(island.asked == [wanted])
        // A second press does not ask again.
        island.press(Self.enter)
        #expect(island.asked == [wanted])
    }

    @Test func itStopsAtBothEnds() {
        var island = opened()
        island.press(Self.up)
        for _ in 0..<60 { island.press(Self.left) }
        #expect(island.model.wantedSize == sizes.smallest)
        for _ in 0..<60 { island.press(Self.right) }
        #expect(island.model.wantedSize == sizes.largest)
    }

    @Test func escapeTakesTheSizeBackAndThenClosesTheIsland() {
        var island = opened()
        island.press(Self.up, Self.left)
        island.send(.escape)
        #expect(island.model.isExpanded && island.model.selectedControl == .size(nil))
        island.press(Self.enter)
        #expect(island.asked.isEmpty)
        island.send(.escape)
        #expect(!island.model.isExpanded)
    }

    /// A copy can be larger or smaller than all that the slider has. A key towards that end has nowhere to go.
    @Test(arguments: [true, false])
    func aKeyThatChangesNothingChoosesNothing(larger: Bool) {
        var island = Island(video(after: larger ? sizes.largest + 1_000_000 : sizes.smallest - 1_000), now: now)
        island.send(.shortcut)
        island.press(Self.up, larger ? Self.right : Self.left)
        #expect(island.model.selectedControl == .size(nil))
        island.press(Self.enter)
        #expect(island.asked.isEmpty)
        // The other way there are sizes.
        island.press(larger ? Self.left : Self.right)
        #expect(island.model.wantedSize != nil)
    }

    /// A size that was not made is not kept for later.
    @Test func goingOnToAButtonTakesTheSizeBack() {
        var island = opened()
        island.press(Self.up, Self.left, Self.up, Self.down)
        #expect(island.model.selectedControl == .size(nil))
    }

    @Test func thereIsNoneWhileTheVideoIsMade() {
        var island = opened()
        island.press(Self.up, Self.left)
        island.send(.upsert(video(working: true), alert: false))
        #expect(island.model.wantedSize == nil)
        // The slider is gone, so left and right go from button to button, and Return asks for no size.
        island.press(Self.enter, Self.right, Self.right, Self.enter)
        #expect(island.asked.isEmpty && island.model.selectedAction == island.model.pageActions.first?.id)
    }

    /// The island can have the keyboard only because VoiceOver is on. The keys may be for the app in front.
    @Test func keysThatMayBeForAnotherAppDoNotMoveIt() {
        var behavior = IslandBehavior()
        behavior.voiceOver = true
        var island = Island(video(), now: now, behavior: behavior)
        island.send(.command(.expand))
        island.press(Self.up, Self.left, Self.enter)
        #expect(island.model.selectedControl == nil && island.asked.isEmpty)
    }

    /// VoiceOver moves it by its own action, which is never meant for the app in front. Return is.
    @Test func voiceOverMovesItWithoutTheKeys() throws {
        var behavior = IslandBehavior()
        behavior.voiceOver = true
        var island = Island(video(), now: now, behavior: behavior)
        island.send(.command(.expand))
        island.send(.moveSize(larger: false))
        let first = try #require(island.model.wantedSize)
        island.send(.moveSize(larger: false))
        #expect(try #require(island.model.wantedSize) < first)
        #expect(island.model.keyedControl == nil)
        island.press(Self.enter, Self.tab)
        #expect(island.asked.isEmpty && island.model.wantedSize != nil)
        // Escape is not for the slider either, and closes the island at once.
        island.send(.escape)
        #expect(!island.model.isExpanded && island.model.wantedSize == nil)
    }

    @Test func voiceOverAndTheKeysMoveOneSize() throws {
        var island = opened()
        island.send(.moveSize(larger: false))
        let first = try #require(island.model.wantedSize)
        #expect(island.model.keyedControl == .size(first))
        island.press(Self.left)
        let second = try #require(island.model.wantedSize)
        #expect(second < first)
        island.send(.moveSize(larger: false))
        #expect(try #require(island.model.wantedSize) < second)
        // VoiceOver is switched on while the keys are on the slider of an island that the keys did not open.
        var hovered = Island(video(), now: now)
        hovered.send(.command(.expand))
        hovered.press(Self.up)
        var behavior = IslandBehavior()
        behavior.voiceOver = true
        hovered.send(.setBehavior(behavior))
        hovered.send(.moveSize(larger: false))
        #expect(hovered.model.wantedSize != nil && hovered.model.keyedControl == nil)
    }

    @Test func leftAndRightStillGoFromButtonToButton() {
        #expect(IslandKeyChord(code: Self.right).actionEvent(on: nil) == .selectAction(forward: true))
        #expect(IslandKeyChord(code: Self.left).actionEvent(on: .action("undo")) == .selectAction(forward: false))
        #expect(IslandKeyChord(code: Self.left, command: true).actionEvent(on: .size(nil)) == nil)
    }
}
