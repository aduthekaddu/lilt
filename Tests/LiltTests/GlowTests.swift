import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("The glow along the edge")
struct GlowTests {
    /// The outline goes on with the speed two fingers gave it. A glow that is only drawn from then on has none, and
    /// was seen inside the island as a second edge, up to 14 points from the first.
    @Test func itStaysOnTheEdgeWhileTheIslandOpens() async throws {
        let island = DrawnIsland(MotionSystem(), height: 170)
        defer { island.close() }
        island.controller.updateAppearance(surface: .black, accent: ActivityColor(red: 0, green: 1, blue: 0), ambientGlow: true)
        try await island.settle()
        var seen = 0
        // On a busy Mac a picture takes so long that one opening gives too few of them.
        for _ in 0..<8 where seen < 4 {
            for step in 1...5 {
                island.controller.send(.pull(Double(step) * 6))
                try await Task.sleep(for: .milliseconds(16))
            }
            island.controller.send(.swipe(.down))
            let end = Date() + 0.4
            while Date() < end {
                let picture = try island.picture()
                // Under the middle of every page there is only the island.
                let rows = stride(from: 168.0, to: 33, by: -0.5)
                if let edge = rows.first(where: { picture.alpha(x: 0, y: $0) > 250 }), let glow = rows.first(where: { picture.green(x: 0, y: $0) > 8 }) {
                    #expect(edge - glow <= 1.5, "The edge is at \(edge), the glow at \(glow).")
                    seen += 1
                }
                try await Task.sleep(for: .milliseconds(12))
            }
            island.controller.send(.command(.collapse))
            try await island.settle()
        }
        #expect(seen >= 4)
    }
}
