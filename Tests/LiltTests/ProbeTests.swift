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

    /// Every real photo, then the reveal, frame by frame: seen as it happens, seen on opening the island, and for a page of text.
    @Test func film() async throws {
        for name in ["chelsea", "astronaut", "coffee"] {
            let photo = Self.photos.appendingPathComponent(name + ".png"), started = Date()
            let result = await FileTransformer.run(.removeBackground, on: [photo])
            print("PROBE", name, result, Date().timeIntervalSince(started))
            guard case .made(let made, _) = result else { continue }
            try? FileManager.default.copyItem(at: made[0], to: Self.out.appendingPathComponent("cut-\(name).png"))
        }
        let cat = Self.photos.appendingPathComponent("chelsea.png"), page = Self.photos.appendingPathComponent("page.png")
        let cut = FileWork.Phase.made(["/tmp/chelsea-cutout.png"], summary: "284 KB")
        try await film("a", 900, .removeBackground, cat, cut, made: Self.out.appendingPathComponent("cut-chelsea.png"), opensLate: false)
        try await film("b", 901, .removeBackground, cat, cut, made: Self.out.appendingPathComponent("cut-chelsea.png"), opensLate: true)
        let started = Date()
        guard case .read(let reading) = await FileTransformer.run(.copyText, on: [page]) else { return }
        print("PROBE page", Date().timeIntervalSince(started), reading.areas.count, reading.text)
        try await film("c", 902, .copyText, page, .read(reading), made: nil, opensLate: false)
    }

    private func film(_ name: String, _ number: Int, _ kind: FileTransformKind, _ file: URL, _ end: FileWork.Phase, made: URL?, opensLate: Bool) async throws {
        let work = FileWork(number: number, kind: kind, files: [file.path]), id = work.activityID
        FilePictures.shared.want(work)
        let rig = GalleryScene.Rig(openSize: .standard)
        func show(_ phase: FileWork.Phase, alert: Bool = false) {
            var next = work
            next.phase = phase
            rig.host.upsert(Activity(id: id, source: FileWork.source, priority: .active, content: .files(next), startedAt: rig.clock), alert: alert)
        }
        func open() {
            rig.controller.send(.command(.expand))
            rig.controller.send(.selectPage(.activity(id)))
        }
        show(.working(nil))
        if !opensLate { open() }
        let canvas = rig.controller.canvasSize
        let view = IslandEnvironment(state: rig.controller.state, actions: IslandActions(), artwork: rig.artwork, companion: rig.companion) { _ in }
            .frame(width: canvas.width, height: canvas.height).background(Color(red: 0.4, green: 0.4, blue: 0.5))
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: canvas.width, height: canvas.height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1.2))
        var frames: [(TimeInterval, NSBitmapImageRep)] = []
        func snap(_ label: TimeInterval) {
            let part = NSRect(x: canvas.width / 2 - 245, y: hosting.isFlipped ? 0 : canvas.height - 180, width: 490, height: 180)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 980, pixelsHigh: 360, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return }
            rep.size = part.size
            hosting.cacheDisplay(in: part, to: rep)
            frames.append((label, rep))
        }
        snap(-1)
        if let made { await FilePictures.shared.load(made, for: work) }
        show(end, alert: true)
        if opensLate {
            try await Task.sleep(for: .seconds(0.8))
            snap(-0.5)
            open()
        }
        let start = Date()
        while Date().timeIntervalSince(start) < 1.7 {
            snap(Date().timeIntervalSince(start))
            try await Task.sleep(for: .milliseconds(25))
        }
        print("PROBE frames", name, frames.map { ($0.0 * 100).rounded() / 100 })
        for (index, frame) in frames.enumerated() { try frame.1.representation(using: .png, properties: [:])?.write(to: Self.out.appendingPathComponent(String(format: "film-\(name)-%02d.png", index))) }
        window.orderOut(nil)
    }
}
