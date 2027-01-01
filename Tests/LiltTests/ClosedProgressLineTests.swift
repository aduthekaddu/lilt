import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("The progress line on the closed island")
struct ClosedProgressLineTests {
    /// It came with the first frame of a close, across the page and far from the edge, and lights up at the end instead.
    @Test(arguments: [false, true])
    func itLightsUpOnceTheIslandHasClosed(underFingers: Bool) async throws {
        let island = DrawnIsland(MotionSystem(), height: 170)
        defer { island.close() }
        let controller = island.controller
        controller.updateProgressLine(true)
        controller.updateAppearance(surface: .black, accent: ActivityColor(red: 0, green: 1, blue: 0), ambientGlow: false)
        controller.send(.upsert(Activity(id: "tea", source: "test", priority: .active,
                                         content: .timer(TimerContent(label: "Tea", duration: 600, endsAt: Date() + 60)), startedAt: Date()), alert: false))
        controller.send(.command(.expand))
        try await island.settle()
        /// How far down the line is, which is one colour all along. The time left passes the same place in digits.
        func line(_ picture: DrawnIsland.Picture) -> Double? {
            stride(from: 168.0, to: 20, by: -0.5).first { y in stride(from: -60.0, through: 0, by: 4).allSatisfy { picture.green(x: $0, y: y) > 12 } }
        }
        #expect(line(try island.picture()) == nil)

        for step in 1...5 where underFingers {
            controller.send(.pull(Double(step) * -6))
            try await Task.sleep(for: .milliseconds(16))
        }
        controller.send(.swipe(.up))
        let end = Date() + 0.8
        while Date() < end {
            let picture = try island.picture()
            let edge = stride(from: 168.0, to: 0, by: -0.5).first { picture.alpha(x: 0, y: $0) > 200 } ?? 0
            if let line = line(picture) { #expect(abs(edge - line) < 10, "The line is at \(line), the edge at \(edge).") }
            try await Task.sleep(for: .milliseconds(4))
        }
        try await island.settle()
        #expect(line(try island.picture()) != nil)
    }
}
