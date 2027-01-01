import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// Only the scenes asked for, so a look takes seconds.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil), .serialized)
struct MirrorPicturesProbe {
    @Test func draw() async throws {
        let wanted = (ProcessInfo.processInfo.environment["LILT_GALLERY_ONLY"] ?? "").split(separator: " ").map(String.init)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scene in GalleryScene.all + GalleryScene.homeTools where wanted.contains(where: scene.name.hasPrefix) {
                group.addTask { try await scene.draw(to: GalleryTests.folder) }
            }
            for size in OpenSize.allCases where size != .standard {
                for scene in GalleryScene.all where scene.name == "mirror-shut" || scene.name == "mirror-refused" { group.addTask { try await scene.draw(to: GalleryTests.folder, openSize: size) } }
            }
            group.addTask { try await GalleryScene.draw(GalleryScene.mirrorControls, canvas: CGSize(width: 1272, height: 249), to: GalleryTests.folder.appendingPathComponent("mirror-controls.png")) }
            try await group.waitForAll()
        }
    }
}
