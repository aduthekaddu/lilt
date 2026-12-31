import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

@MainActor
@Suite("Probe", .enabled(if: ProcessInfo.processInfo.environment["LILT_PROBE"] != nil), .serialized)
struct ProbeTests {
    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LILT_PROBE"] ?? NSTemporaryDirectory())

    /// A 40 MB screen recording from the ask to the result, with the island as it is seen meanwhile.
    @Test func recording() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try Film(width: 3024, height: 1964, seconds: 7, rate: 48_000_000).write(to: folder.appendingPathComponent("Screen Recording.mov"))
        func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
        print("PROBE clip", size(clip))

        let rig = GalleryScene.Rig(openSize: .standard), source = FileWorkSource()
        source.start(rig.host)
        var actions = IslandActions()
        actions.viewFileWork = { source.viewed($0, $1) }
        let canvas = rig.controller.canvasSize
        let view = IslandEnvironment(state: rig.controller.state, actions: actions, artwork: rig.artwork, companion: rig.companion) { _ in }
            .frame(width: canvas.width, height: canvas.height).background(Color(red: 0.4, green: 0.4, blue: 0.5))
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: canvas.width, height: canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        var count = 0
        func snap(_ film: String) throws {
            let part = NSRect(x: canvas.width / 2 - 245, y: hosting.isFlipped ? 0 : canvas.height - 180, width: 490, height: 180)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 980, pixelsHigh: 360, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return }
            rep.size = part.size
            hosting.cacheDisplay(in: part, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: Self.out.appendingPathComponent(String(format: "film-\(film)-%02d.png", count)))
            count += 1
        }

        for (film, kind) in [("a", FileTransformKind.makeSmaller), ("b", .fit8MB), ("c", .makeGIF)] {
            count = 0
            var result: FileTransformResult?
            let started = Date(), usage = cpu()
            let work = try #require(source.begin(kind, [clip]) { result = $0 })
            try await Task.sleep(for: .seconds(0.4))
            try snap(film)
            rig.controller.send(.command(.expand))
            rig.controller.send(.selectPage(.activity(work.activityID)))
            var steps = 0
            while result == nil, Date().timeIntervalSince(started) < 90 {
                try await Task.sleep(for: .milliseconds(100))
                steps += 1
                if steps % 8 == 0, count < 7 { try snap(film) }
            }
            print("PROBE", film, kind, result as Any, "seconds", Date().timeIntervalSince(started), "cpu", cpu() - usage, "steps", rig.controller.model.activities[work.activityID]?.content as Any)
            if case .made(let made, _) = result {
                print("PROBE size", made[0].lastPathComponent, size(made[0]), MediaShrinker.facts(made[0])?.facts as Any)
                if kind == .makeGIF { try? FileManager.default.copyItem(at: made[0], to: Self.out.appendingPathComponent("made.gif")) }
            }
            for _ in 0..<8 {
                try snap(film)
                try await Task.sleep(for: .milliseconds(120))
            }
            source.dismiss(work.activityID)
            rig.controller.send(.command(.collapse))
            try await Task.sleep(for: .seconds(0.6))
        }
        window.orderOut(nil)
    }

    private func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
}
