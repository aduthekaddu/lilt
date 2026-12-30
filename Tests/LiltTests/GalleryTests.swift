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
        for scene in GalleryScene.all {
            try await scene.draw(to: Self.folder)
        }
    }
}
