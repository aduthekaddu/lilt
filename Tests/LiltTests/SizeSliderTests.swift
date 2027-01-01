import AppKit
import LiltCore
import Testing
@testable import Lilt

/// The size slider on the page of a smaller video, in an island that has the keyboard.
@MainActor
@Suite("The size slider on the page")
struct SizeSliderTests {
    /// A video of 72.4 MB that was brought to 30 MB.
    private func video() -> Activity {
        var work = FileWork(number: 1, kind: .makeSmaller, files: ["/tmp/lilt-no-such.mov"], phase: .made(["/tmp/lilt-no-such-small.mp4"], summary: "72.4 MB to 30 MB"))
        work.saving = FileSaving(before: 72_400_000, after: 30_000_000)
        work.sizes = SizeChoice(MediaFacts(bytes: 72_400_000, duration: 60, width: 3024, height: 1964, frameRate: 60, videoRate: 9_500_000, audioRate: 128_000, channels: 2))
        return Activity(id: work.activityID, source: FileWork.source, priority: .active, content: .files(work), startedAt: Date())
    }

    @Test func thePanelsKeysMoveItAndReturnAsksForThatSize() throws {
        _ = NSApplication.shared
        let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        controller.watchClicks = { _ in nil }
        let window = IslandWindow(controller: controller, actions: IslandActions(), artwork: ArtworkProvider())
        defer {
            controller.send(.command(.collapse))
            window.panel.contentView = nil
            window.panel.close()
        }
        var asked: [Int64] = [], pressed: [String] = []
        controller.onResize = { asked.append($1) }
        controller.onAction = { pressed.append($1) }
        let activity = video()
        controller.send(.upsert(activity, alert: false))
        controller.send(.command(.expand))
        controller.send(.selectPage(.activity(activity.id)))

        for _ in 0...controller.model.pageActions.count { #expect(window.panel.onKey?(IslandKeyChord(code: 48)) == true) }
        #expect(controller.state.selectedControl == .size(nil))
        // Held down, left goes on.
        for isRepeat in [false, true, true] { #expect(window.panel.onKey?(IslandKeyChord(code: 123, isRepeat: isRepeat)) == true) }
        let wanted = try #require(controller.model.wantedSize)
        #expect(wanted < 30_000_000 && asked.isEmpty)
        #expect(window.panel.onKey?(IslandKeyChord(code: 36)) == true)
        #expect(asked == [wanted] && pressed.isEmpty)
    }

    /// The words on the page say what Return would make, as they do under the finger.
    @Test func thePageSaysWhichSizeTheKeysChose() async throws {
        let island = OpenIsland(.home)
        defer { island.close() }
        let activity = video()
        island.controller.send(.upsert(activity, alert: false))
        island.controller.send(.selectPage(.activity(activity.id)))
        #expect(await !island.spoken().contains { $0.words.hasPrefix("Fit in") })
        island.controller.send(.selectAction(forward: false))
        island.controller.send(.stepSize(larger: false))
        let size = FileWork.size(try #require(island.controller.model.wantedSize))
        #expect(await island.spoken().contains { $0.words == "Fit in \(size)" })
        island.controller.send(.escape)
        #expect(await !island.spoken().contains { $0.words.hasPrefix("Fit in") })
        #expect(island.controller.model.isExpanded)
    }

    /// VoiceOver and the keys move the same slider, one after the other in any order.
    @Test func returnMakesTheSizeThatIsShown() async throws {
        let island = OpenIsland(.home)
        defer { island.close() }
        var asked: [Int64] = []
        island.controller.onResize = { asked.append($1) }
        let activity = video()
        island.controller.send(.upsert(activity, alert: false))
        island.controller.send(.selectPage(.activity(activity.id)))
        func stepUp() async throws {
            try #require(await island.spoken().first { $0.words.hasPrefix("Size") }).increase()
        }
        func title() async -> String? { await island.spoken().map(\.words).first { $0.hasPrefix("Fit in") } }
        try await stepUp()
        try await stepUp()
        #expect(await title() != nil)
        // VoiceOver's step brought the keys along.
        #expect(island.controller.state.selectedControl == .size(island.controller.model.wantedSize))
        island.controller.send(.stepSize(larger: false))
        #expect(await title() == "Fit in \(FileWork.size(try #require(island.controller.model.wantedSize)))")
        try await stepUp()
        try await stepUp()
        let shown = await title()
        island.controller.send(.pressSelectedAction)
        #expect(asked.count == 1 && shown == asked.first.map { "Fit in \(FileWork.size($0))" })
    }

    /// Where the sizes are close together, one step along the slider can round back to the size it came from.
    @Test func voiceOverReachesTheLargestSize() async throws {
        let sizes = try #require([10.0, 30, 60, 300, 1800].compactMap { duration in
            SizeChoice(MediaFacts(bytes: 17_000_000, duration: duration, width: 1920, height: 1080, frameRate: 30, videoRate: 17_000_000 * 8 / duration, audioRate: 0, channels: 0))
        }.first { $0.largest < $0.smallest * 3 })
        var work = FileWork(number: 1, kind: .makeSmaller, files: ["/tmp/lilt-no-such.mov"], phase: .made(["/tmp/lilt-no-such-small.mp4"], summary: ""))
        work.saving = FileSaving(before: 17_000_000, after: sizes.smallest)
        work.sizes = sizes
        let island = OpenIsland(.home)
        defer { island.close() }
        island.controller.send(.upsert(Activity(id: work.activityID, source: FileWork.source, priority: .active, content: .files(work), startedAt: Date()), alert: false))
        island.controller.send(.selectPage(.activity(work.activityID)))
        func slider() async throws -> SpokenElement { try #require(await island.pointer.spoken().first { $0.words.hasPrefix("Size") }) }
        await island.pointer.settle(0.3)
        #expect(try await slider().words == "Size: \(FileWork.size(sizes.smallest))")
        for _ in 0..<40 {
            try await slider().increase()
            await island.pointer.settle(0.02)
        }
        #expect(try await slider().words == "Size: \(FileWork.size(sizes.largest))")
    }
}
