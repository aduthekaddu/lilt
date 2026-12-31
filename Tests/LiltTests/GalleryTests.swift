import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// Draws the island in many states to picture files, so a design can be looked at without a screen,
/// a pointer or a running app. It runs only when asked: `scripts/gallery.sh <folder>`.
@MainActor
@Suite("Gallery", .enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil), .serialized)
struct GalleryTests {
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LILT_GALLERY"] ?? NSTemporaryDirectory())
    static let notch = NotchMetrics(width: 185, height: 32, hasNotch: true)

    @Test func island() async throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        // Icons are read in the background, and a picture is drawn once.
        _ = await FileIconCache.shared.icon(for: "/Applications/Safari.app")
        // Each picture waits for its animations to end, and they do not depend on each other.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scene in GalleryScene.all { group.addTask { try await scene.draw(to: Self.folder) } }
            for size in OpenSize.allCases where size != .standard {
                for scene in GalleryScene.all where scene.name.hasPrefix("agent-open") || scene.name.hasPrefix("line-") || scene.name == "home" { group.addTask { try await scene.draw(to: Self.folder, openSize: size) } }
            }
            group.addTask { try await GalleryScene.draw(GalleryScene.faces, canvas: CGSize(width: 780, height: 400), to: Self.folder.appendingPathComponent("faces.png")) }
            try await group.waitForAll()
        }
    }
}
