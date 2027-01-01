import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// Only the scenes asked for, so a look takes seconds.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil), .serialized)
struct DevicesPicturesProbe {
    @Test func draw() async throws {
        let wanted = (ProcessInfo.processInfo.environment["LILT_GALLERY_ONLY"] ?? "").split(separator: " ").map(String.init)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scene in GalleryScene.all where wanted.contains(where: scene.name.hasPrefix) {
                group.addTask { try await scene.draw(to: GalleryTests.folder) }
            }
            for size in OpenSize.allCases where size != .standard {
                for scene in GalleryScene.all where scene.name == "devices-page" || scene.name == "devices-page-modes" { group.addTask { try await scene.draw(to: GalleryTests.folder, openSize: size) } }
            }
            try await group.waitForAll()
        }
    }

    /// The pop-up's rings part of the way, and the names of the symbols.
    @Test func symbols() {
        for kind in DeviceKind.allCases {
            for part in DeviceBattery.Part.allCases where NSImage(systemSymbolName: kind.symbol(of: part), accessibilityDescription: nil) == nil { print("PROBE missing symbol \(kind) \(part) \(kind.symbol(of: part))"); Issue.record("missing symbol \(kind.symbol(of: part))") }
        }
        for name in ["Normal", "AudioTransparency", "ActiveNoiseCancellation", "Automatic", "AutoANC", "Adaptive"] {
            let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AVOutputDeviceBluetoothListeningMode" + name)
            print("PROBE mode \(name): \(symbol.map { $0.assumingMemoryBound(to: NSString.self).pointee as String } ?? "none")")
        }
    }
}
