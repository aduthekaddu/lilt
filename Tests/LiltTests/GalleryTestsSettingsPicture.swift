import AppKit
import LiltCore
import Testing
@testable import Lilt

/// Lab only: a picture of the quick line's settings page.
@MainActor
@Suite("GalleryTests settings picture", .enabled(if: ProcessInfo.processInfo.environment["LILT_GALLERY"] != nil))
struct GalleryTestsSettingsPicture {
    @Test func draw() async throws {
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LILT_GALLERY"]!)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltSettingsPicture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let island = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let preferences = Preferences(defaults: MemoryDefaults())
        preferences.lineShortcut = IslandShortcut(keyCode: 40, modifiers: [.control, .option])
        let book = LineBook(snippets: [LineSnippet(name: "sig", text: "Best,\nAda"), LineSnippet(name: "address", text: "1 Main Street, Springfield")],
                            commands: [LineCommand(name: "deploy", script: "cd ~/code/site && make deploy"), LineCommand(name: "flush", script: "dscacheutil -flushcache", showsOutput: true)],
                            tape: [.init(line: "6*7", answer: "42", copied: "42")])
        let file = folder.appendingPathComponent("quick-line.json")
        try JSONEncoder().encode(book).write(to: file)
        let source = QuickLineSource(line: QuickLine(), host: ActivityHost(controller: island), reach: .init(
            timers: TimerSource(defaults: MemoryDefaults()), keepAwake: KeepAwakeSource(acquireAssertion: { _ in 1 }, releaseAssertion: { _ in }),
            clipboard: ClipboardSource(pasteboard: .withUniqueName(), storageDirectory: folder, imageDirectory: folder, frontApp: { nil }),
            send: { _ in }, model: { island.model }, media: { _ in }, openSettings: {}), file: file, apps: LineApps(folders: []), openFile: { _ in })
        let hotKey = GlobalHotKey { _, _ in NSObject() }, lineKey = GlobalHotKey { _, _ in NSObject() }
        lineKey.set(preferences.lineShortcut)
        let controller = SettingsWindowController(preferences: preferences, hudReplacement: SystemHUDReplacement(), hotKey: hotKey)
        controller.quickLine = (source, lineKey)
        controller.state.page = .quickLine
        let window = controller.makeWindow()
        window.setFrame(NSRect(x: -20000, y: -20000, width: window.frame.width, height: 760), display: true)
        window.alphaValue = 0
        window.orderFrontRegardless()
        await until(looks: 200) { window.title == "Quick Line" }
        await until(looks: 60) { false }
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("settings-quick-line.png"))
        window.close()
    }
}
