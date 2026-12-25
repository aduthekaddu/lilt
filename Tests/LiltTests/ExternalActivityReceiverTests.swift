import Foundation
import Testing
@testable import Lilt
import LiltCore

/// Requests as other processes send them, against the island's model.
@MainActor
@Suite("External activities")
struct ExternalActivityReceiverTests {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
                                              behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let receiver = ExternalActivityReceiver()

    init() {
        receiver.start(ActivityHost(controller: controller))
    }

    @discardableResult
    private func send(_ title: String, id: String = "build", at uptime: TimeInterval, clock: Date) throws -> CommandReply.Outcome {
        receiver.handle(try ExternalActivityRequest(action: .upsert, id: id, title: title).encoded(), now: clock, uptime: uptime)
    }

    private func title(_ id: String = "build") -> String? {
        guard case .generic(let content) = controller.model.activities[ActivityID("ext:cli/\(id)")]?.content else { return nil }
        return content.title
    }

    /// The clock is set back an hour, by hand or by the time server, between two updates.
    @Test func updatesKeepArrivingWhenTheClockGoesBack() throws {
        defer { receiver.stop() }
        try send("One", at: 100, clock: noon)
        #expect(title() == "One")
        try send("Two", at: 101, clock: noon - 3_600)
        #expect(title() == "Two")
        try send("Three", at: 102, clock: noon - 3_599)
        #expect(title() == "Three")
    }

    @Test func aClockThatJumpsForwardLiftsNoLimit() throws {
        defer { receiver.stop() }
        try send("One", at: 100, clock: noon)
        try send("Two", at: 100.01, clock: noon + 3_600)
        #expect(title() == "One")
        try send("Three", at: 100.06, clock: noon + 3_600)
        #expect(title() == "Three")
    }

    @Test func aFloodIsCutOffAndRecovers() throws {
        defer { receiver.stop() }
        var refused = 0
        // Ids that differ, so only the limit for all of them together can refuse; past 16 the island is full.
        for n in 1...50 {
            if case .refused(let reason) = try send("\(n)", id: "a\(n)", at: 100, clock: noon), reason.contains("too many requests") { refused += 1 }
        }
        #expect(refused == 10)
        // A second later there is room again.
        #expect(try send("Later", id: "a1", at: 101, clock: noon + 1) == .accepted())
        #expect(title("a1") == "Later")
    }
}
