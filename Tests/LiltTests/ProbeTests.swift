import AppKit
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("Probe", .enabled(if: ProcessInfo.processInfo.environment["LILT_PROBE"] != nil), .serialized)
struct ProbeTests {
    /// What the page says, and when, while the very first and the second text are read on this Mac.
    @Test func aFirstReading() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rig = GalleryScene.Rig(openSize: .standard), source = FileWorkSource(pasteboard: NSPasteboard(name: NSPasteboard.Name("lilt-probe")))
        source.start(rig.host)
        for round in 1...3 {
            let letter = try #require(FilePicture.letter.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let file = folder.appendingPathComponent("letter \(round).png")
            try #require(NSBitmapImageRep(cgImage: letter).representation(using: .png, properties: [:])).write(to: file)
            var result: FileTransformResult?, last = ""
            let started = ContinuousClock.now
            let work = try #require(source.begin(.copyText, [file]) { result = $0 })
            while result == nil, ContinuousClock.now - started < .seconds(120) {
                if case .files(let now)? = rig.controller.model.activities[work.activityID]?.content {
                    let line = "\(now.progress.map { "\($0)" } ?? "-") \(now.detail)"
                    if line != last { print("PROBE round", round, ContinuousClock.now - started, line) }
                    last = line
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            var words = 0
            if case .read(let reading)? = result { words = reading.text.split(whereSeparator: \.isWhitespace).count }
            print("PROBE round", round, ContinuousClock.now - started, "done, words:", words)
        }
    }
}
