import AppKit
import CoreImage
import LiltCore
import SwiftUI
@testable import Lilt

/// The island while it works on files, and the tray for them. Nothing here is anybody's file: every picture is drawn.
extension GalleryScene {
    static let files: [GalleryScene] = [
        scene(101, "files-cutout-working", .open(nil), .removeBackground, "plant.jpg", .working(nil)),
        scene(102, "files-cutout", .open(nil), .removeBackground, "plant.jpg", cutout),
        scene(103, "files-cutout-peek", .peek, .removeBackground, "plant.jpg", cutout),
        scene(104, "files-cutout-compact", .compact, .removeBackground, "plant.jpg", .working(nil)),
        scene(105, "files-cutouts", .open(nil), .removeBackground, "plant.jpg", .made((1...3).map { "/tmp/gallery/plant \($0)-cutout.png" }, summary: "3 cutouts, 1 left out")),
        scene(106, "files-reading", .open(nil), .copyText, "Letter from the harbor office.pdf", .working(0.4), FilePicture.letter),
        scene(107, "files-reading-compact", .compact, .copyText, "letter.pdf", .working(0.4), FilePicture.letter),
        scene(108, "files-read", .open(nil), .copyText, "letter.pdf", .read(FileReading(text: FilePicture.words.joined(separator: "\n"), areas: FilePicture.wordAreas, codes: [])), FilePicture.letter),
        scene(109, "files-read-peek", .peek, .copyText, "letter.pdf", .read(FileReading(text: FilePicture.words.joined(separator: "\n"), areas: FilePicture.wordAreas, codes: [])), FilePicture.letter),
        scene(110, "files-code", .open(nil), .copyText, "poster.png", .read(code("https://example.com/menu?table=4", words: "Our menu")), FilePicture.poster),
        scene(111, "files-code-peek", .peek, .copyText, "poster.png", .read(code("https://example.com/menu?table=4")), FilePicture.poster),
        scene(112, "files-wifi", .open(nil), .copyText, "poster.png", .read(code("WIFI:S:Harbor Guest;T:WPA;P:none;;")), FilePicture.poster),
        scene(113, "files-failed", .open(nil), .removeBackground, "letter.png", failed, FilePicture.letter),
        scene(114, "files-failed-peek", .peek, .removeBackground, "letter.png", failed, FilePicture.letter),
        scene(115, "files-zipping", .open(nil), .compress, "Holiday films", .working(nil), nil),
        scene(118, "files-video-working", .open(nil), .makeSmaller, "Screen Recording at 9.41.mov", .working(0.46), FilePicture.screen),
        scene(119, "files-video-compact", .compact, .makeSmaller, "Screen Recording at 9.41.mov", .working(0.46), FilePicture.screen),
        scene(120, "files-video-waiting", .open(nil), .makeGIF, "Screen Recording at 9.52.mov", .working(nil), FilePicture.screen, isWaiting: true),
        scene(121, "files-video-waiting-compact", .compact, .makeGIF, "Screen Recording at 9.52.mov", .working(nil), FilePicture.screen, isWaiting: true),
        scene(122, "files-video", .open(nil), .makeSmaller, "Screen Recording at 9.41.mov", smaller, FilePicture.screen, saving: FileSaving(before: 72_400_000, after: 7_600_000)),
        scene(123, "files-video-peek", .peek, .makeSmaller, "Screen Recording at 9.41.mov", smaller, FilePicture.screen, saving: FileSaving(before: 72_400_000, after: 7_600_000)),
        scene(124, "files-gif", .open(nil), .makeGIF, "clip.mov", .made(["/tmp/gallery/clip.gif"], summary: "3.1 MB"), FilePicture.screen),
        scene(125, "files-split", .open(nil), .splitPDF, "letter.pdf", .made(["/tmp/gallery/letter pages"], summary: "12 pages"), FilePicture.letter),
        scene(126, "files-sound", .open(nil), .makeSmaller, "Interview.wav", .working(0.7), nil),
        scene(127, "files-video-too-long", .open(nil), .fit8MB, "Holiday film.mov", refused(.fit8MB, "Holiday film.mov", .tooLong), FilePicture.screen),
        videoWithKeys(129, "files-video-keys", []),
        videoWithKeys(130, "files-video-keys-moved", [.stepSize(larger: true), .stepSize(larger: true), .stepSize(larger: true)]),
        GalleryScene(name: "files-duo", look: .duo) { rig in
            timer(rig, TimerContent(label: "Tea", duration: 240, endsAt: rig.clock + 97))
            show(rig, 116, .copyText, "letter.pdf", .working(0.4), FilePicture.letter)
        },
        GalleryScene(name: "files-bubble", look: .compact) { rig in
            show(rig, 117, .copyText, "letter.pdf", .working(0.4), FilePicture.letter)
            timer(rig, TimerContent(label: "Tea", duration: 240, endsAt: rig.clock + 97))
        },
        GalleryScene(name: "files-reading-first", look: .open(FileWork.activityID(128))) { rig in
            show(rig, 128, .copyText, "letter.pdf", .working(0.5), FilePicture.letter, isPreparing: true)
        },
    ]

    /// The keys are on the slider, and have moved it.
    private static func videoWithKeys(_ number: Int, _ name: String, _ keys: [IslandEvent]) -> GalleryScene {
        // Its own events open the page, so there is no peek to wait for.
        GalleryScene(name: name, look: .peek) { rig in
            show(rig, number, .makeSmaller, "Screen Recording at 9.41.mov", smaller, FilePicture.screen, saving: FileSaving(before: 72_400_000, after: 7_600_000))
            for event in [.dismissPeek, .command(.expand), .selectPage(.activity(FileWork.activityID(number))), .selectAction(forward: false)] + keys { rig.controller.send(event) }
        }
    }

    private static let cutout = FileWork.Phase.made(["/tmp/gallery/plant-cutout.png"], summary: "1.2 MB")

    private static let smaller = FileWork.Phase.made(["/tmp/gallery/Screen Recording at 9.41-small.mp4"], summary: "72.4 MB to 7.6 MB")
    private static var failed: FileWork.Phase { refused(.removeBackground, "letter.png", .noSubject) }

    private static func refused(_ kind: FileTransformKind, _ file: String, _ reason: FileTransformRefusal) -> FileWork.Phase {
        let words = FileTransformPlan.refusal(kind, of: [file], because: [reason])
        return .failed(title: words.title, reason: words.reason)
    }

    private static func code(_ payload: String, words: String = "") -> FileReading {
        FileReading(text: words, areas: [], codes: [ReadCode(payload: payload, isQR: true, area: FilePicture.codeArea)])
    }

    /// Each has a number of its own, since they are drawn side by side and `FilePictures` is shared.
    private static func scene(_ number: Int, _ name: String, _ look: Look, _ kind: FileTransformKind, _ file: String, _ phase: FileWork.Phase,
                              _ picture: @autoclosure @escaping @MainActor () -> NSImage? = FilePicture.plant, saving: FileSaving? = nil, isWaiting: Bool = false) -> GalleryScene {
        let look = if case .open = look { Look.open(FileWork.activityID(number)) } else { look }
        return GalleryScene(name: name, look: look) { show($0, number, kind, file, phase, picture(), saving: saving, isWaiting: isWaiting) }
    }

    private static func show(_ rig: Rig, _ number: Int, _ kind: FileTransformKind, _ file: String, _ phase: FileWork.Phase, _ picture: NSImage?,
                             saving: FileSaving? = nil, isWaiting: Bool = false, isPreparing: Bool = false) {
        var work = FileWork(number: number, kind: kind, files: ["/tmp/gallery/\(file)"], phase: phase)
        (work.saving, work.isWaiting, work.isPreparing) = (saving, isWaiting, isPreparing)
        if let saving { work.sizes = SizeChoice(MediaFacts(bytes: saving.before, duration: 60, width: 3024, height: 1964, frameRate: 60, videoRate: 9_500_000, audioRate: 128_000, channels: 2)) }
        if let picture { FilePictures.shared.store(before: picture, for: work.activityID) }
        if case .made = phase { FilePictures.shared.store(after: FilePicture.plantAlone, for: work.activityID) }
        rig.host.upsert(Activity(id: work.activityID, source: FileWork.source, priority: .active, content: .files(work), startedAt: rig.clock), alert: !work.isWorking)
    }

    /// The tray for a few kinds of files.
    static let trays: [(name: String, names: [String])] = [
        ("tray", []), ("tray-pictures", ["a.jpg", "b.heic"]), ("tray-pdf", ["scan.pdf"]), ("tray-zip", ["old.zip"]), ("tray-folder", ["Holiday"]), ("tray-video", ["clip.mov"]), ("tray-sound", ["song.wav"]),
    ]

    static func tray(for names: [String]) -> (view: some View, size: CGSize) {
        let state = TrayState()
        state.actions = TrayAction.fitting(names)
        state.isShown = true
        let size = FloatingTray.cardSize(columns: state.columns)
        let canvas = CGSize(width: size.width + 80, height: size.height + 80)
        return (FloatingTrayView(state: state) { _, _ in false }.frame(width: canvas.width, height: canvas.height).background(Color(white: 0.45)), canvas)
    }
}

/// Drawn stand-ins for the files people drop: a photo with a subject, that subject alone, a letter and a poster.
@MainActor
enum FilePicture {
    static let plant = image(draw(CGSize(width: 900, height: 660)) { drawRoom($0); drawPlant($0) })
    static let plantAlone = image(draw(CGSize(width: 900, height: 660)) { drawPlant($0) })

    static let words = ["Harbor Office", "Dear Sam,", "the boat to the outer islands leaves at seven", "every morning from the end of April. It takes", "bicycles, dogs and up to forty people. Please",
                        "be at the pier ten minutes before, as the", "captain does not like to wait.", "Bring a jacket. It is colder out there than", "it looks from the town.", "See you soon,", "Mara"]
    /// Where `letter` has them, line by line.
    static let wordAreas = words.enumerated().map { index, words in
        PictureArea(x: 0.12, y: 0.1 + Double(index) * 0.072 + (index > 0 ? 0.03 : 0), width: Double(words.count) * 0.0165, height: 0.036)
    }
    static let letter = image(draw(CGSize(width: 620, height: 860)) { size in
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (text, area) in zip(words, wordAreas) {
            let font = NSFont(name: "Georgia", size: text == words[0] ? 30 : 22) ?? .systemFont(ofSize: 22)
            (text as NSString).draw(at: NSPoint(x: area.x * size.width, y: size.height * (1 - area.y - area.height)), withAttributes: [.font: font, .foregroundColor: NSColor(white: 0.15, alpha: 1)])
        }
    })

    static let codeArea = PictureArea(x: 0.25, y: 0.34, width: 0.5, height: 0.4)
    static let poster = image(draw(CGSize(width: 640, height: 800)) { size in
        NSColor(red: 0.98, green: 0.93, blue: 0.84, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        ("Our menu" as NSString).draw(at: NSPoint(x: 170, y: 610), withAttributes: [.font: NSFont.systemFont(ofSize: 66, weight: .heavy), .foregroundColor: NSColor(red: 0.25, green: 0.2, blue: 0.3, alpha: 1)])
        let place = NSRect(x: codeArea.x * size.width, y: (1 - codeArea.y - codeArea.height) * size.height, width: codeArea.width * size.width, height: codeArea.height * size.height)
        NSGraphicsContext.current?.imageInterpolation = .none
        if let code = qr("https://example.com/menu?table=4") { NSGraphicsContext.current?.cgContext.draw(code, in: place) }
    })

    /// A recorded screen: a window with a sidebar, some lines and a chart.
    static let screen = image(draw(CGSize(width: 1200, height: 750)) { size in
        NSGradient(colors: [NSColor(red: 0.98, green: 0.62, blue: 0.45, alpha: 1), NSColor(red: 0.55, green: 0.36, blue: 0.72, alpha: 1)])?.draw(in: NSRect(origin: .zero, size: size), angle: 60)
        let window = NSRect(x: 130, y: 90, width: 940, height: 570)
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ colour: NSColor) {
            colour.setFill()
            NSBezierPath(roundedRect: NSRect(x: window.minX + x, y: window.minY + y, width: width, height: height), xRadius: radius, yRadius: radius).fill()
        }
        box(0, 0, 940, 570, 22, NSColor(white: 0.98, alpha: 1))
        box(0, 0, 230, 570, 22, NSColor(white: 0.90, alpha: 1))
        for (index, colour) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() { box(26 + CGFloat(index) * 32, 526, 20, 20, 10, colour) }
        for row in 0..<7 { box(28, 440 - CGFloat(row) * 48, row % 3 == 1 ? 120 : 160, 18, 9, NSColor(white: row == 2 ? 0.45 : 0.75, alpha: 1)) }
        box(270, 480, 330, 34, 12, NSColor(white: 0.25, alpha: 1))
        for row in 0..<3 { box(270, 425 - CGFloat(row) * 34, row == 2 ? 380 : 620, 16, 8, NSColor(white: 0.80, alpha: 1)) }
        for (index, height) in [90, 150, 120, 210, 180, 255, 230].enumerated() { box(270 + CGFloat(index) * 90, 40, 58, CGFloat(height), 12, NSColor(red: 0.35, green: 0.52, blue: 0.95, alpha: 1)) }
    })

    static func qr(_ words: String) -> CGImage? {
        guard let code = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(words.utf8)])?.outputImage else { return nil }
        return CIContext().createCGImage(code, from: code.extent)
    }

    static func draw(_ size: CGSize, _ body: (CGSize) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        body(size)
        return context.makeImage()!
    }

    private static func image(_ picture: CGImage) -> NSImage { NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height)) }

    /// A wall, a table, and the light of a window.
    private static func drawRoom(_ size: CGSize) {
        let table = size.height * 0.24
        NSGradient(colors: [NSColor(red: 0.62, green: 0.70, blue: 0.74, alpha: 1), NSColor(red: 0.84, green: 0.85, blue: 0.80, alpha: 1)])?
            .draw(in: NSRect(x: 0, y: table, width: size.width, height: size.height - table), angle: 30)
        NSGradient(colors: [NSColor(red: 0.46, green: 0.31, blue: 0.22, alpha: 1), NSColor(red: 0.70, green: 0.51, blue: 0.37, alpha: 1)])?
            .draw(in: NSRect(x: 0, y: 0, width: size.width, height: table), angle: 90)
        for x in [0.62, 0.80] {
            let pane = NSBezierPath()
            pane.move(to: NSPoint(x: size.width * x, y: size.height * 0.95))
            for (dx, y) in [(0.14, 0.95), (0.08, 0.52), (-0.06, 0.52)] { pane.line(to: NSPoint(x: size.width * (x + dx), y: size.height * y)) }
            NSColor(white: 1, alpha: 0.28).setFill()
            pane.fill()
        }
        NSColor(white: 0, alpha: 0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: size.width * 0.36, y: size.height * 0.07, width: size.width * 0.38, height: size.height * 0.08)).fill()
    }

    private static func drawPlant(_ size: CGSize) {
        let foot = NSPoint(x: size.width * 0.5, y: size.height * 0.40)
        for (angle, length, shade) in [(-68.0, 230.0, 0.50), (66, 240, 0.46), (-40, 300, 0.58), (42, 290, 0.55), (-14, 330, 0.66), (17, 320, 0.62), (0, 250, 0.74)] {
            let leaf = NSBezierPath(), width = length * 0.17
            leaf.move(to: .zero)
            leaf.curve(to: NSPoint(x: 0, y: length), controlPoint1: NSPoint(x: -width, y: length * 0.3), controlPoint2: NSPoint(x: -width, y: length * 0.75))
            leaf.curve(to: .zero, controlPoint1: NSPoint(x: width, y: length * 0.75), controlPoint2: NSPoint(x: width, y: length * 0.3))
            var place = AffineTransform(translationByX: foot.x, byY: foot.y)
            place.rotate(byDegrees: angle)
            leaf.transform(using: place)
            NSGradient(colors: [NSColor(hue: 0.38, saturation: 0.62, brightness: shade * 0.72, alpha: 1), NSColor(hue: 0.33, saturation: 0.52, brightness: shade, alpha: 1)])?.draw(in: leaf, angle: 90 + angle)
        }
        let pot = NSBezierPath()
        pot.move(to: NSPoint(x: size.width * 0.40, y: size.height * 0.42))
        pot.line(to: NSPoint(x: size.width * 0.60, y: size.height * 0.42))
        pot.line(to: NSPoint(x: size.width * 0.575, y: size.height * 0.12))
        pot.curve(to: NSPoint(x: size.width * 0.425, y: size.height * 0.12), controlPoint1: NSPoint(x: size.width * 0.56, y: size.height * 0.095), controlPoint2: NSPoint(x: size.width * 0.44, y: size.height * 0.095))
        pot.close()
        let clay = [NSColor(red: 0.93, green: 0.58, blue: 0.42, alpha: 1), NSColor(red: 0.72, green: 0.36, blue: 0.24, alpha: 1)]
        NSGradient(colors: clay)?.draw(in: pot, angle: -10)
        NSGradient(colors: clay)?.draw(in: NSBezierPath(roundedRect: NSRect(x: size.width * 0.385, y: size.height * 0.38, width: size.width * 0.23, height: size.height * 0.075), xRadius: 9, yRadius: 9), angle: -10)
    }
}
