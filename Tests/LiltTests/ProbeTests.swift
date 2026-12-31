import AppKit
import ImageIO
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

@MainActor
@Suite("Probe", .enabled(if: ProcessInfo.processInfo.environment["LILT_PROBE"] != nil), .serialized)
struct ProbeTests {
    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LILT_PROBE"] ?? NSTemporaryDirectory())
    static let photos = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LILT_PHOTOS"] ?? NSTemporaryDirectory())

    /// The reveal, frame by frame, of a real photo.
    @Test func film() async throws {
        let work = FileWork(number: 900, kind: .removeBackground, files: [Self.photos.appendingPathComponent("chelsea.png").path])
        for name in ["chelsea", "astronaut", "coffee"] {
            let photo = Self.photos.appendingPathComponent(name + ".png"), started = Date()
            let result = await FileTransformer.run(.removeBackground, on: [photo])
            print("PROBE", name, result, Date().timeIntervalSince(started))
            guard case .made(let made, _) = result else { continue }
            try? FileManager.default.copyItem(at: made[0], to: Self.out.appendingPathComponent("cut-\(name).png"))
        }
        FilePictures.shared.want(work)
        let rig = GalleryScene.Rig(openSize: .standard)
        let id = work.activityID
        func show(_ phase: FileWork.Phase, alert: Bool = false) {
            var next = work
            next.phase = phase
            rig.host.upsert(Activity(id: id, source: FileWork.source, priority: .active, content: .files(next), startedAt: rig.clock), alert: alert)
        }
        show(.working(nil))
        rig.controller.send(.command(.expand))
        rig.controller.send(.selectPage(.activity(id)))
        let canvas = rig.controller.canvasSize
        let view = IslandEnvironment(state: rig.controller.state, actions: IslandActions(), artwork: rig.artwork, companion: rig.companion) { _ in }
            .frame(width: canvas.width, height: canvas.height).background(Color(red: 0.4, green: 0.4, blue: 0.5))
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: canvas.width, height: canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1.5))
        var frames: [(TimeInterval, NSBitmapImageRep)] = []
        func snap(_ label: TimeInterval) {
            let y = hosting.isFlipped ? 0 : canvas.height - 180
            let part = NSRect(x: canvas.width / 2 - 225, y: y, width: 450, height: 180)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 360, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return }
            rep.size = part.size
            hosting.cacheDisplay(in: part, to: rep)
            frames.append((label, rep))
        }
        for i in 0..<3 {
            snap(-1 + Double(i) * 0.3)
            try await Task.sleep(for: .milliseconds(300))
        }
        await FilePictures.shared.load(Self.out.appendingPathComponent("cut-chelsea.png"), for: work)
        show(.made(["/tmp/chelsea-cutout.png"], summary: "284 KB"), alert: true)
        let start = Date()
        while Date().timeIntervalSince(start) < 1.6 {
            snap(Date().timeIntervalSince(start))
            try await Task.sleep(for: .milliseconds(30))
        }
        print("PROBE frames", frames.map { ($0.0 * 100).rounded() / 100 })
        for (index, frame) in frames.enumerated() { try frame.1.representation(using: .png, properties: [:])?.write(to: Self.out.appendingPathComponent(String(format: "film-%02d.png", index))) }
        window.orderOut(nil)
    }
}
