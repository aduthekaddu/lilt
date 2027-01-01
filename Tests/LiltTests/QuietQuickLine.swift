import AppKit
import LiltCore
@testable import Lilt

extension QuickLineSource {
    /// A quick line with nothing behind it, for the settings. Nothing is written in its folder unless a test changes the book.
    static func quiet(_ edit: (inout LineBook) -> Void = { _ in }) -> QuickLineSource {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiltSettings-\(UUID().uuidString)", isDirectory: true)
        let island = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let source = QuickLineSource(line: QuickLine(), host: ActivityHost(controller: island), reach: .init(
            timers: TimerSource(defaults: MemoryDefaults()), keepAwake: KeepAwakeSource(acquireAssertion: { _ in 1 }, releaseAssertion: { _ in }),
            clipboard: ClipboardSource(pasteboard: .withUniqueName(), storageDirectory: folder, imageDirectory: folder, frontApp: { nil }),
            send: { _ in }, model: { island.model }, media: { _ in }, openSettings: {}), file: folder.appendingPathComponent("quick-line.json"),
            apps: LineApps(folders: []), openFile: { _ in })
        var book = LineBook()
        edit(&book)
        source.line.show(book)
        return source
    }
}
