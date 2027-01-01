import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

/// Temporary: pictures the gallery cannot take, never part of a pull request.
extension PointerTests {
@MainActor
@Suite("Tmp", .enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil), .serialized)
struct TmpGalleryTests {
    private func save(_ view: NSView, as name: String) throws {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try FileManager.default.createDirectory(at: GalleryTests.folder, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: GalleryTests.folder.appendingPathComponent(name + ".png"))
    }

    @Test(.disabled()) func rowInTheHand() async throws {
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        preferences.haptics = false
        let pointer = OffscreenPointer(ToolboxSettings(preferences: preferences, isOnScreen: true).formStyle(.grouped).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 540, height: 700))
        defer { pointer.close() }
        await pointer.settle(0.6)
        let spoken = await pointer.spoken()
        let grip = pointer.area(of: try #require(spoken.first { $0.words.hasPrefix("Move Timers") }))
        let start = CGPoint(x: grip.midX + 60, y: grip.midY)
        await pointer.move(to: start)
        await pointer.press(start)
        for y in stride(from: 4.0, through: 100, by: 4) { await pointer.drag(to: CGPoint(x: start.x, y: start.y + y)) }
        try save(pointer.panel.contentView!, as: "held-row")
        await pointer.release(CGPoint(x: start.x, y: start.y + 100))
    }

    @Test(.disabled()) func buttonInTheHand() async throws {
        let island = PointedIsland()
        defer { island.close() }
        var toolbox = Toolbox()
        island.actions.movePage = { [controller = island.controller] in
            toolbox.move($0, behind: $1, shown: $2)
            controller.send(.setBehavior(IslandBehavior(haptics: false, toolbox: toolbox)))
        }
        _ = island.timers.startTimer(duration: 600, label: "Tea")
        let activities = ActivityHost(controller: island.controller)
        for part in [LiltPart.nowPlaying, .shelf] {
            activities.upsert(Activity(id: ActivityID(part.rawValue), source: part.sources[0], priority: .active,
                                       content: .generic(GenericContent(title: part.title, symbol: part.symbol)), startedAt: Date()), alert: false)
        }
        island.hover()
        island.controller.send(.selectPage(.home))
        await island.until { island.controller.pendingWork == 0 }
        await island.pointer.settle(0.6)
        let spoken = await island.pointer.spoken()
        let home = island.pointer.area(of: try #require(spoken.first { $0.words == "Home" && $0.can(#selector(NSAccessibilityProtocol.accessibilityPerformPress)) }))
        let start = CGPoint(x: home.midX, y: home.midY)
        try save(island.pointer.panel.contentView!, as: "held-button-0")
        await island.pointer.press(start)
        await island.pointer.settle(0.45)
        try save(island.pointer.panel.contentView!, as: "held-button-1")
        // Out over both timers, a picture after every step, and then while the others settle.
        for step in 1...14 {
            await island.pointer.drag(to: CGPoint(x: start.x - Double(step) * 3.2, y: start.y))
            try save(island.pointer.panel.contentView!, as: String(format: "glide-%02d", step))
        }
        for step in 15...20 {
            await island.pointer.settle(0.03)
            try save(island.pointer.panel.contentView!, as: String(format: "glide-%02d", step))
        }
        await island.pointer.release(CGPoint(x: start.x - 14 * 3.2, y: start.y))
        for step in 21...26 {
            await island.pointer.settle(0.03)
            try save(island.pointer.panel.contentView!, as: String(format: "glide-%02d", step))
        }
    }

    /// Why Return did nothing: which window and which order of modifiers hears of it.
    @Test func whoHearsReturn() async throws {
        final class Heard { var order: [String] = [] }
        NSApplication.shared.setActivationPolicy(.regular)
        for (name, style) in [("split-outside", 0), ("split-inside", 1), ("split-on-split", 2), ("plain-list", 3)] {
            let heard = Heard()
            struct Sidebar: View {
                let style: Int, heard: Heard
                @LocalState private var query = ""
                @LocalState private var chosen: Int?
                var body: some View {
                    let list = List(0..<5, id: \.self, selection: $chosen) { Text("Row \($0) \(query)").tag($0) }
                    switch style {
                    case 0, 3: list.searchable(text: $query, placement: .sidebar).onSubmit(of: .search) { heard.order.append("submit \(query)") }
                    case 1: list.onSubmit(of: .search) { heard.order.append("submit \(query)") }.searchable(text: $query, placement: .sidebar)
                    default: list
                    }
                }
            }
            struct Root: View {
                let style: Int, heard: Heard
                @LocalState private var query = ""
                var body: some View {
                    switch style {
                    case 3: Sidebar(style: style, heard: heard)
                    case 2: NavigationSplitView { Sidebar(style: style, heard: heard) } detail: { Text("x") }
                        .searchable(text: $query, placement: .sidebar).onSubmit(of: .search) { heard.order.append("submit \(query)") }
                    default: NavigationSplitView { Sidebar(style: style, heard: heard) } detail: { Text("x") }
                    }
                }
            }
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 700, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: Root(style: style, heard: heard))
            window.setContentSize(NSSize(width: 700, height: 400))
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .seconds(1))
            func field(in view: NSView) -> NSSearchField? { (view as? NSSearchField) ?? view.subviews.lazy.compactMap(field).first }
            guard let search = field(in: window.contentView!.superview!) else { print("RETURN", name, "no search field"); continue }
            window.makeFirstResponder(search)
            (window.firstResponder as? NSTextView)?.insertText("glas", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(500))
            for _ in 0..<2 {
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                NSApp.sendEvent(key)
                try await Task.sleep(for: .milliseconds(400))
            }
            print("RETURN", name, heard.order, "key:", window.isKeyWindow, "action:", search.action as Any, "delegate:", search.delegate.map { String(describing: type(of: $0)) } as Any, "first:", String(describing: window.firstResponder))
            window.close()
        }
    }

    @Test func realWindow() async throws {
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        NSApplication.shared.setActivationPolicy(.regular)
        let settings = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement(), mediaBridge: MediaBridgeStatus(health: .working), hotKeys: HotKeys())
        preferences.shortcuts[.island] = IslandShortcut(keyCode: 37, modifiers: [.control, .option])
        settings.show(.toolbox)
        let window = try #require(settings.window)
        window.setFrameOrigin(NSPoint(x: 60, y: 60))
        for (name, page, query) in [("toolbox", SettingsPage.toolbox, ""), ("shortcuts", .shortcuts, ""), ("glass", .appearance, "glass"), ("island", .island, ""), ("music", .nowPlaying, ""), ("lyrics", .nowPlaying, "karaoke"), ("cpu", .toolbox, "cpu")] {
            settings.state.page = page
            settings.state.query = query
            if query == "glass" { settings.state.show("surfaceStyle") }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .milliseconds(query == "glass" ? 700 : 1500))
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", GalleryTests.folder.appendingPathComponent("window-\(name).png").path]
            try shot.run()
            while shot.isRunning { try await Task.sleep(for: .milliseconds(50)) }
            print("screencapture", name, shot.terminationStatus, window.isKeyWindow)
        }
        window.close()
    }
}
}
