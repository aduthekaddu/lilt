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
            for scene in GalleryScene.all + GalleryScene.homeTools { group.addTask { try await scene.draw(to: Self.folder) } }
            for size in OpenSize.allCases where size != .standard {
                for scene in GalleryScene.all + GalleryScene.homeTools where ["agent-open", "home", "line-"].contains(where: scene.name.hasPrefix) { group.addTask { try await scene.draw(to: Self.folder, openSize: size) } }
            }
            group.addTask { try await GalleryScene.drawSettings(to: Self.folder) }
            group.addTask { try await GalleryScene.draw(GalleryScene.faces, canvas: CGSize(width: 780, height: 400), to: Self.folder.appendingPathComponent("faces.png")) }
            group.addTask { try await GalleryScene.draw(GalleryScene.cardTools, canvas: CGSize(width: 516, height: 272), to: Self.folder.appendingPathComponent("agent-card-tools.png")) }
            group.addTask { try await GalleryScene.draw(GalleryScene.tuneStrip, canvas: CGSize(width: 990, height: 1430), to: Self.folder.appendingPathComponent("tune-strip.png")) }
            try await group.waitForAll()
        }
        // Not among the others, which keep the main thread busy: what these do once they are on screen, such as taking a
        // subject off its background, has to be over in time.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scene in GalleryScene.files { group.addTask { try await scene.draw(to: Self.folder) } }
            for tray in GalleryScene.trays {
                group.addTask { @MainActor in
                    let card = GalleryScene.tray(for: tray.names)
                    try await GalleryScene.draw(card.view, canvas: card.size, to: Self.folder.appendingPathComponent(tray.name + ".png"))
                }
            }
            try await group.waitForAll()
        }
    }

    /// The pages of Liltlets, those that come with Lilt among them, and what Settings says about one.
    @Test func liltlets() async throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scene in GalleryScene.liltlets { group.addTask { try await scene.draw(to: Self.folder) } }
            for size in OpenSize.allCases where size != .standard {
                for scene in GalleryScene.liltlets where ["liltlet-tea", "liltlet-clock"].contains(scene.name) { group.addTask { try await scene.draw(to: Self.folder, openSize: size) } }
            }
            group.addTask { try await GalleryScene.drawLiltletSettings(to: Self.folder) }
            try await group.waitForAll()
        }
    }

    /// The page that connects agents, and what it shows before it changes a file.
    @Test func agentSettings() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-gallery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for target in [AgentHookTarget.claude, .codex, .gemini] {
            let file = home.appendingPathComponent(target.configPath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("""
                {
                  "model": "opus",
                  "permissions": {
                    "allow": ["Bash(make:*)", "Bash(swift test:*)"]
                  },
                  "hooks": {
                    "Stop": [
                      {
                        "hooks": [{ "type": "command", "command": "say done" }]
                      }
                    ]
                  }
                }

                """.utf8).write(to: file)
        }
        let page = AgentConnections(home: home, cliPath: "/Applications/Lilt.app/Contents/Helpers/lilt")
        page.refresh()
        func sheet(_ name: String) async throws {
            let review = try #require(page.review)
            for scheme in [ColorScheme.light, .dark] {
                let view = AgentChangeSheet(review: review, confirm: {}, cancel: {}).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
                // As tall as the sheet makes itself.
                try await GalleryScene.draw(view, canvas: NSHostingView(rootView: view).fittingSize, to: Self.folder.appendingPathComponent("settings-\(name)-\(scheme).png"),
                                            appearance: NSAppearance(named: scheme == .dark ? .darkAqua : .aqua))
            }
        }
        page.connect(.claude)
        try await sheet("connect")
        page.confirm()
        let settings = AgentSettings(preferences: Preferences(defaults: MemoryDefaults()), connections: page).formStyle(.grouped)
        try await GalleryScene.draw(settings, canvas: CGSize(width: 540, height: 760), to: Self.folder.appendingPathComponent("settings-agents.png"), appearance: NSAppearance(named: .aqua))
        let file = home.appendingPathComponent(AgentHookTarget.claude.configPath)
        try Data(String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"opus\"", with: "\"haiku\"").utf8).write(to: file)
        page.undo(.claude)
        try await sheet("undo-more")
        page.review = nil
        page.connect(.opencode)
        try await sheet("plugin")
        page.review = nil
        page.setReadsLimits(true)
        try await sheet("limits")
        try Data(#"{"model":"opus","env":{"API_KEY":"sk-secret"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#.utf8).write(to: file)
        page.connect(.claude)
        try await sheet("one-line")
        page.confirm()
        try Data(#"{"model":"opus","env":{"API_KEY":"sk-secret"}"#.utf8).write(to: file)
        page.undo(.claude)
        try await sheet("not-plain")
        page.review = nil
        try await GalleryScene.draw(settings, canvas: CGSize(width: 540, height: 760), to: Self.folder.appendingPathComponent("settings-agents-dark.png"), appearance: NSAppearance(named: .darkAqua))
    }
}
