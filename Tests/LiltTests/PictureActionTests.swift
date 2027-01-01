import AppKit
import ImageIO
import LiltCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Lilt

/// Remove Background and Copy Text on real files, with Vision itself.
@MainActor
@Suite("Cutouts and text from pictures")
struct PictureActionTests {
    /// A folder of its own that is gone after the test, and nothing is left in it but what the test expects.
    private final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-pictures-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }

        func write(_ picture: CGImage, _ name: String, _ type: UTType = .png, properties: [CFString: Any] = [:]) throws -> URL {
            let file = url.appendingPathComponent(name)
            let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
            try #require(CGImageDestinationFinalize(destination))
            return file
        }
    }

    private func picture(_ picture: NSImage) throws -> CGImage { try #require(picture.cgImage(forProposedRect: nil, context: nil, hints: nil)) }

    private func read(_ file: URL) throws -> CGImage {
        try #require(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    }

    /// Red, green, blue and alpha at a share of its width and height, from the top left.
    private func pixel(_ picture: CGImage, _ x: Double, _ y: Double) throws -> [Double] {
        let rep = NSBitmapImageRep(cgImage: picture)
        let colour = try #require(rep.colorAt(x: Int(x * Double(picture.width)), y: Int(y * Double(picture.height)))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent].map(Double.init)
    }

    private func text(_ urls: [URL]) async throws -> FileReading {
        let result = await FileTransformer.run(.copyText, on: urls)
        guard case .read(let reading) = result else { throw Unexpected(result: result) }
        return reading
    }

    private struct Unexpected: Error { let result: FileTransformResult }

    // MARK: - Cutouts

    @Test func aCutoutIsANewPictureAsLargeAsTheOriginalWithoutItsBackground() async throws {
        let folder = try Folder()
        // Taken with the camera on its side, at a place nobody needs to know.
        let upright = try picture(FilePicture.plant)
        let photo = try folder.write(try turned(upright), "plant.jpg", .jpeg, properties: [
            kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 37.7, kCGImagePropertyGPSLongitude: 122.4],
        ])
        let before = try Data(contentsOf: photo)
        guard case .made(let made, _, _) = await FileTransformer.run(.removeBackground, on: [photo]) else {
            Issue.record("no cutout")
            return
        }

        #expect(folder.names == ["plant-cutout.png", "plant.jpg"])
        #expect(try Data(contentsOf: photo) == before)
        let cutout = try read(made[0].url)
        #expect(cutout.width == upright.width && cutout.height == upright.height)
        for (x, y) in [(0.02, 0.02), (0.98, 0.02), (0.02, 0.97), (0.98, 0.97), (0.1, 0.5)] { #expect(try pixel(cutout, x, y)[3] == 0, "\(x) \(y)") }
        // The middle of the pot is as it was.
        let pot = try pixel(cutout, 0.5, 0.75), was = try pixel(upright, 0.5, 0.75)
        #expect(pot[3] == 1)
        for (now, then) in zip(pot, was) { #expect(abs(now - then) < 0.06) }
        let properties = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(made[0].url as CFURL, nil)), 0, nil) as? [CFString: Any]
        #expect(properties?[kCGImagePropertyGPSDictionary] == nil)
    }

    /// Counterclockwise, as a camera on its side stores what orientation 6 turns back.
    private func turned(_ picture: CGImage) throws -> CGImage {
        FilePicture.draw(CGSize(width: picture.height, height: picture.width)) { size in
            let context = NSGraphicsContext.current!.cgContext
            context.translateBy(x: size.width, y: 0)
            context.rotate(by: .pi / 2)
            context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
    }

    @Test func aPictureWithoutASubjectAndOneThatMovesMakeNothing() async throws {
        let folder = try Folder()
        let plain = try folder.write(FilePicture.draw(CGSize(width: 400, height: 300)) { NSColor.systemTeal.setFill(); NSRect(origin: .zero, size: $0).fill() }, "plain.png")
        #expect(await FileTransformer.run(.removeBackground, on: [plain]) == .nothing([.noSubject]))
        let moving = folder.url.appendingPathComponent("moving.gif")
        let gif = try #require(CGImageDestinationCreateWithURL(moving as CFURL, UTType.gif.identifier as CFString, 2, nil))
        for _ in 0..<2 { CGImageDestinationAddImage(gif, try picture(FilePicture.plant), nil) }
        try #require(CGImageDestinationFinalize(gif))
        #expect(await FileTransformer.run(.removeBackground, on: [moving]) == .nothing([.animated]))
        #expect(folder.names == ["moving.gif", "plain.png"])
    }

    @Test func aFolderThatCannotBeWrittenInLosesNothing() async throws {
        let folder = try Folder(), shelf = try Folder()
        let photo = try folder.write(try picture(FilePicture.plant), "plant.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path) }
        guard case .made(let made, let summary, _) = await FileTransformer.run(.removeBackground, on: [photo], fallback: shelf.url) else {
            Issue.record("no cutout")
            return
        }
        #expect(made.map(\.url.path) == [shelf.url.appendingPathComponent("plant-cutout.png").path])
        #expect(summary.hasSuffix("only on the shelf"))
        #expect(folder.names == ["plant.png"])
    }

    /// A small disk of its own, mounted for the test.
    private final class Disk {
        let url: URL
        private let folder: Folder
        private var device: String?

        /// It takes seconds, and the other tests need the threads meanwhile.
        init(megabytes: Int) async throws {
            folder = try Folder()
            url = folder.url.appendingPathComponent("disk", isDirectory: true)
            let image = folder.url.appendingPathComponent("disk.dmg").path, place = url.path
            let words = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result {
                        try Self.hdiutil("create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "LiltTest", image)
                        return try Self.hdiutil("attach", "-nobrowse", "-mountpoint", place, image)
                    })
                }
            }
            device = words.split(whereSeparator: \.isWhitespace).first { $0.hasPrefix("/dev/") }.map(String.init)
        }

        deinit { pull() }

        func pull() {
            guard let device else { return }
            self.device = nil
            #expect(throws: Never.self) { try Self.hdiutil("detach", device, "-force") }
        }

        /// Leaves no more room than `spare` bytes.
        func fill(leaving spare: Int) throws {
            let free = try #require(FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize] as? Int)
            try Data(repeating: 1, count: max(0, free - spare)).write(to: url.appendingPathComponent("rest"))
        }

        private struct Failure: Error { let words: String }

        @discardableResult
        private static func hdiutil(_ arguments: String...) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            (process.standardOutput, process.standardError) = (output, output)
            try process.run()
            let words = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if process.terminationStatus != 0 { throw Failure(words: "\(arguments[0]): \(words)") }
            return words
        }
    }

    @Test(arguments: [FileTransformKind.removeBackground, .convertToPNG, .mergePDF, .compress])
    func aFullDiskSaysSoAndLosesNothing(kind: FileTransformKind) async throws {
        let disk = try await Disk(megabytes: 12), folder = try Folder()
        let drawn = try folder.write(try picture(FilePicture.plant), "plant.png")
        let photo = disk.url.appendingPathComponent("plant.png")
        try FileManager.default.copyItem(at: drawn, to: photo)
        try disk.fill(leaving: 8_000)
        #expect(await FileTransformer.run(kind, on: [photo], fallback: folder.url.appendingPathComponent("shelf")) == .nothing([.noSpace]))
        #expect(try Data(contentsOf: photo) == Data(contentsOf: drawn))
        #expect(try FileManager.default.contentsOfDirectory(atPath: disk.url.path).filter { !$0.hasPrefix(".") }.sorted() == ["plant.png", "rest"])
    }

    /// As it is while it is still being downloaded, or on a card that was pulled out. What is missing would come out grey.
    @Test(arguments: [UTType.jpeg, .png]) func halfAPictureIsNotTakenForAWholeOne(type: UTType) async throws {
        let folder = try Folder()
        let whole = try folder.write(try picture(FilePicture.poster), "whole", type), half = folder.url.appendingPathComponent("half.\(type.preferredFilenameExtension ?? "")")
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count / 2).write(to: half)
        for kind in [FileTransformKind.optimizeImage, .convertToPNG, .convertToJPEG, .stripMetadata, .mergePDF, .copyText] {
            #expect(await FileTransformer.run(kind, on: [half]) == .nothing([.failed]), "\(kind)")
        }
        #expect(folder.names == [half.lastPathComponent, "whole"])
    }

    /// Also what comes out of an archive, which is a folder more often than not.
    @Test func aFolderFromALockedPlaceIsOnTheShelf() async throws {
        let folder = try Folder(), shelf = try Folder()
        let files = try (1...2).map { try folder.write(try picture(FilePicture.poster), "\($0).png") }
        let archive = try #require(FileCompressor.run(files, or: shelf.url)).url
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path) }
        guard case .made(let made, let summary, _) = await FileTransformer.run(.extractArchive, on: [archive], fallback: shelf.url) else {
            Issue.record("nothing came out")
            return
        }
        #expect(made[0].url.deletingLastPathComponent().path == shelf.url.path && summary.hasSuffix("only on the shelf"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: made[0].url.path).sorted() == ["1.png", "2.png"])
        #expect(folder.names == ["1.png", "2.png", "Archive.zip"])
        // It goes with its place there.
        ClipboardShelf.discard([made[0].url.path], in: shelf.url, keeping: []) { (try? FileManager.default.removeItem(at: $0)) != nil }
        #expect(shelf.names.isEmpty)
    }

    /// A stick that is pulled out halfway takes its pictures with it, and nothing else.
    @Test func aPulledDiskEndsTheWork() async throws {
        let disk = try await Disk(megabytes: 60), shelf = try Folder()
        let source = try picture(FilePicture.plant)
        let photos = try (1...6).map { index in
            let file = disk.url.appendingPathComponent("\(index).png")
            let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, source, nil)
            try #require(CGImageDestinationFinalize(destination))
            return file
        }
        let control = FileWorkControl { share in if share > 0.3 { disk.pull() } }
        guard case .nothing(let refusals) = await FileTransformer.run(.convertToPNG, on: photos, control: control, fallback: shelf.url) else {
            Issue.record("something was made of nothing")
            return
        }
        #expect(!refusals.isEmpty)
        #expect(shelf.names.isEmpty)
    }

    @Test(arguments: [FileTransformKind.removeBackground, .copyText, .convertToJPEG, .mergePDF, .compress], [false, true])
    func whatIsStoppedLeavesNothing(kind: FileTransformKind, halfway: Bool) async throws {
        let folder = try Folder()
        let photos = try (1...4).map { try folder.write(try picture(FilePicture.letter), "\($0).png") }
        // `ditto` does not say how far it is.
        if kind == .compress, halfway { return }
        let stopper = Stopper()
        let control = FileWorkControl { _ in stopper.control?.stop() }
        stopper.control = control
        if !halfway { control.stop() }
        #expect(await FileTransformer.run(kind, on: photos, control: control) == .nothing([]))
        #expect(control.isStopped)
        #expect(folder.names == ["1.png", "2.png", "3.png", "4.png"])
    }

    private final class Stopper: @unchecked Sendable { weak var control: FileWorkControl? }

    // MARK: - Text

    @Test func theWordsOfALetterAreRead() async throws {
        let folder = try Folder()
        let letter = try picture(FilePicture.letter)
        let reading = try await text([try folder.write(letter, "letter.png")])
        for word in ["Harbor Office", "the boat to the outer islands leaves at seven", "See you soon"] { #expect(reading.text.contains(word)) }
        #expect(reading.codes.isEmpty)
        let first = try #require(reading.areas.first), place = FilePicture.wordAreas[0]
        #expect(abs(first.x - place.x) < 0.03 && abs(first.y - place.y) < 0.03)
        #expect(folder.names == ["letter.png"])
    }

    /// A whole long chat in one picture: read at once, Vision finds nothing in it.
    @Test func aTallPictureIsReadToItsEnd() async throws {
        let folder = try Folder()
        let tall = FilePicture.draw(CGSize(width: 700, height: 7000)) { size in
            NSColor.white.setFill()
            NSRect(origin: .zero, size: size).fill()
            for row in 0..<70 {
                ("Message number \(row + 100) of a long evening" as NSString).draw(at: NSPoint(x: 40, y: size.height - 80 - CGFloat(row) * 98), withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
            }
        }
        let lines = try await text([try folder.write(tall, "chat.png")]).text.split(separator: "\n")
        #expect(lines.count == 70)
        for row in [0, 14, 15, 16, 42, 69] { #expect(lines.indices.contains(row) && lines[row].contains("\(row + 100)")) }
    }

    /// Vision takes what is transparent for black.
    @Test(arguments: [0.0, 1]) func wordsOnNothingAreRead(shade: Double) async throws {
        let folder = try Folder()
        let words = FilePicture.draw(CGSize(width: 900, height: 300)) { _ in
            ("Fresh bread every morning" as NSString).draw(at: NSPoint(x: 60, y: 120), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 56), .foregroundColor: NSColor(white: shade, alpha: 1)])
        }
        #expect(try await text([try folder.write(words, "sign.png")]).text == "Fresh bread every morning")
    }

    /// A fax is one file with a picture for each page.
    @Test func everyPageOfAFaxIsRead() async throws {
        let folder = try Folder(), fax = folder.url.appendingPathComponent("fax.tiff")
        let destination = try #require(CGImageDestinationCreateWithURL(fax as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        for page in [FilePicture.letter, FilePicture.poster] { CGImageDestinationAddImage(destination, try picture(page), nil) }
        try #require(CGImageDestinationFinalize(destination))
        let reading = try await text([fax])
        #expect(reading.text.contains("outer islands") && reading.text.contains("menu"))
        // The island shows the first page, and the code is not on that one.
        #expect(reading.codes.map { $0.area == nil } == [true])
    }

    @Test func aCodeIsReadWithTheWordsAroundIt() async throws {
        let folder = try Folder()
        let reading = try await text([try folder.write(try picture(FilePicture.poster), "poster.png")])
        #expect(reading.text == "Our menu")
        #expect(reading.title == "example.com" && reading.codes.map(\.payload) == ["https://example.com/menu?table=4"])
        let area = try #require(reading.codes.first?.area)
        #expect(abs(area.x - FilePicture.codeArea.x) < 0.06 && abs(area.y - FilePicture.codeArea.y) < 0.06)
    }

    @Test func aPDFGivesItsOwnWordsAndAScanWhatIsSeen() async throws {
        let folder = try Folder()
        let file = folder.url.appendingPathComponent("both.pdf")
        var box = CGRect(x: 0, y: 0, width: 620, height: 860)
        let pdf = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
        ("A page that was written and not scanned, with words of its own to copy." as NSString).draw(in: CGRect(x: 60, y: 400, width: 500, height: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
        NSGraphicsContext.current = nil
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        pdf.draw(try picture(FilePicture.letter), in: box)
        pdf.endPDFPage()
        pdf.closePDF()

        let reading = try await text([file])
        #expect(reading.text.replacingOccurrences(of: "\n", with: " ").contains("with words of its own to copy"))
        #expect(reading.text.contains("captain does not like to wait"))

        // A scan that lies on its side is read as it is shown.
        let document = try #require(PDFDocument(url: file))
        document.removePage(at: 0)
        document.page(at: 0)?.rotation = 90
        let onItsSide = folder.url.appendingPathComponent("side.pdf")
        let page = try #require(document.page(at: 0))
        let shown = page.thumbnail(of: CGSize(width: 860, height: 860), for: .cropBox)
        #expect(shown.size.width > shown.size.height)
        try #require(document.write(to: onItsSide))
        #expect(try await text([onItsSide]).text.contains("Harbor Office"))
    }

    @Test func aPDFUnderLockSaysSo() async throws {
        let folder = try Folder()
        let document = PDFDocument()
        document.insert(try #require(PDFPage(image: FilePicture.letter)), at: 0)
        let locked = folder.url.appendingPathComponent("bank.pdf")
        try #require(document.write(to: locked, withOptions: [.userPasswordOption: "a", .ownerPasswordOption: "b"]))
        #expect(await FileTransformer.run(.copyText, on: [locked]) == .nothing([.needsPassword]))

        // Anyone may read this one, and nobody may copy from it.
        let closed = folder.url.appendingPathComponent("closed.pdf")
        let page = try #require(CGContext(closed as CFURL, mediaBox: nil, [kCGPDFContextOwnerPassword: "b", kCGPDFContextAllowsCopying: false] as CFDictionary))
        page.beginPDFPage(nil)
        page.endPDFPage()
        page.closePDF()
        #expect(await FileTransformer.run(.copyText, on: [closed]) == .nothing([.notAllowed]))

        // Put together with others it is counted, not dropped without a word.
        let photo = try folder.write(try picture(FilePicture.plant), "plant.png")
        guard case .made(_, let summary, let skipped) = await FileTransformer.run(.mergePDF, on: [locked, photo]) else {
            Issue.record("no PDF")
            return
        }
        #expect(summary == "1 page PDF, 1 left out" && skipped == [.needsPassword])
    }

    @Test func aPictureWithoutWordsSaysSo() async throws {
        let folder = try Folder()
        let plant = try folder.write(try picture(FilePicture.plant), "plant.png")
        #expect(await FileTransformer.run(.copyText, on: [plant]) == .nothing([.noText]))
        // Beside one with words it is left out, and that is said.
        #expect(try await text([plant, try folder.write(try picture(FilePicture.letter), "letter.png")]).leftOut == 1)
    }
}

/// What the island and the shelf do around a transform. The transforms themselves are made up here.
@MainActor
@Suite("File work on the island")
struct FileWorkSourceTests {
    @MainActor
    private final class Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-work-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let controller = IslandController(notch: .simulated(menuBarHeight: 24), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
        let pasteboard = NSPasteboard.withUniqueName()
        let source: FileWorkSource
        var shelf: [String] = []
        var opened: [URL] = []
        var runs = 0
        var asked: [[URL]] = []
        var limits: [Int64?] = []
        /// Waits here until the test lets it end.
        var answer: CheckedContinuation<FileTransformResult, Never>?
        var control: FileWorkControl?

        init() throws {
            weak var bench: Bench?
            source = FileWorkSource(pasteboard: pasteboard) { work, urls, control in
                await withCheckedContinuation { continuation in
                    Task { @MainActor in
                        bench?.runs += 1
                        bench?.asked.append(urls)
                        bench?.limits.append(work.limit)
                        bench?.control = control
                        bench?.answer = continuation
                    }
                }
            }
            bench = self
            // Every press comes long after the buttons. The test about one that does not has its own clock.
            var seconds = 0.0
            controller.uptime = { seconds += 1; return seconds }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            source.start(ActivityHost(controller: controller))
            source.keep = { [weak self] urls in
                self?.shelf += urls.map(\.path)
                return urls
            }
            source.takeOffShelf = { [weak self] paths in self?.shelf.removeAll { paths.contains($0) } }
            source.open = { [weak self] in self?.opened.append($0) }
            source.trash = { (try? FileManager.default.removeItem(at: $0)) != nil }
        }

        deinit {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }

        func file(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }

        func end(_ result: FileTransformResult) async throws {
            try await until { self.answer != nil }
            answer?.resume(returning: result)
            answer = nil
        }

        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }

        func shown(_ id: ActivityID) -> FileWork? {
            if case .files(let work) = controller.model.activities[id]?.content { work } else { nil }
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    @Test func whatIsMadeGoesOnTheShelfAndUndoTakesItAway() async throws {
        let bench = try Bench(), photo = try bench.file("cat.jpg")
        let work = try #require(bench.source.begin(.removeBackground, [photo]))
        #expect(bench.shown(work.activityID)?.isWorking == true)
        // Asked for twice, it is still done once, and both are told.
        var told = 0
        let again = bench.source.begin(.removeBackground, [photo]) { _ in told += 1 }
        #expect(again?.number == work.number)

        let made = try bench.file("cat-cutout.png")
        try await bench.end(.made([try #require(MadeFile(made))], summary: "1 KB"))
        try await bench.until { bench.shown(work.activityID)?.isDone == true }
        #expect(bench.runs == 1 && told == 1)
        #expect(bench.shelf == [made.path])

        bench.source.perform("undo", on: work.activityID)
        try await bench.until { bench.shown(work.activityID) == nil }
        #expect(!bench.exists(made) && bench.exists(photo) && bench.shelf.isEmpty)
    }

    @Test func undoLeavesAFileThatWasWorkedOnSince() async throws {
        let bench = try Bench()
        let work = try #require(bench.source.begin(.removeBackground, [try bench.file("cat.jpg")]))
        let made = try bench.file("cat-cutout.png")
        try await bench.end(.made([try #require(MadeFile(made))], summary: "1 KB"))
        try await bench.until { bench.shown(work.activityID)?.isDone == true }
        try Data("signed".utf8).write(to: made)
        bench.source.perform("undo", on: work.activityID)
        try await bench.until { bench.shown(work.activityID)?.title == "cat-cutout.png stays" }
        #expect(try Data(contentsOf: made) == Data("signed".utf8))
        #expect(bench.shelf == [made.path])
    }

    /// `/tmp` is a link, and what is in a folder there is listed under `/private/tmp`. The folder is still the same one after its move.
    @Test func aFolderIsKnownAgainAfterItsMoveBehindALink() throws {
        let files = FileManager.default, place = URL(fileURLWithPath: "/tmp/lilt-made-\(UUID().uuidString)", isDirectory: true)
        let staged = place.appendingPathComponent(".staged/pages", isDirectory: true), pages = place.appendingPathComponent("pages", isDirectory: true)
        defer { try? files.removeItem(at: place) }
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: staged.appendingPathComponent("1.pdf"))
        let made = try #require(MadeFile(staged))
        try files.moveItem(at: staged, to: pages)
        #expect(MadeFile(pages)?.isUntouched(in: made.moved(to: pages)) == true)
        try files.moveItem(at: pages.appendingPathComponent("1.pdf"), to: pages.appendingPathComponent("first.pdf"))
        #expect(MadeFile(pages)?.isUntouched(in: made.moved(to: pages)) == false)
    }

    @Test func whereThereIsNoTrashOnlyAnUntouchedFileGoes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for isEdited in [false, true] {
            let file = folder.appendingPathComponent("a.jpg")
            try Data("made".utf8).write(to: file)
            let made = try #require(MadeFile(file))
            if isEdited { try Data("edited".utf8).write(to: file) }
            #expect(made.takeAway { _ in false } == !isEdited)
            #expect(FileManager.default.fileExists(atPath: file.path) == isEdited)
        }
    }

    /// A folder's own date says nothing of what was done further inside.
    @Test func undoSeesWhatWasDoneDeepInAFolder() async throws {
        for isEdited in [false, true] {
            let bench = try Bench(), work = try #require(bench.source.begin(.extractArchive, [try bench.file("site.zip")]))
            let made = bench.folder.appendingPathComponent("site", isDirectory: true), page = made.appendingPathComponent("pages/one.html")
            try FileManager.default.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("one".utf8).write(to: page)
            // Long enough to be on the island.
            try await bench.until { bench.shown(work.activityID) != nil }
            try await bench.end(.made([try #require(MadeFile(made))], summary: "Extracted"))
            try await bench.until { bench.shown(work.activityID)?.isDone == true }
            // The Finder leaves this behind where it has been.
            try Data("view".utf8).write(to: made.appendingPathComponent(".DS_Store"))
            if isEdited { try Data("two".utf8).write(to: page) }
            bench.source.perform("undo", on: work.activityID)
            try await bench.until { isEdited ? bench.shown(work.activityID)?.title == "site stays" : !bench.exists(made) }
            #expect(bench.exists(page) == isEdited)
        }
    }

    @Test func stoppingLeavesAReplacementAndAnEditAlone() async throws {
        let bench = try Bench(), photo = try bench.file("cat.jpg")
        let work = try #require(bench.source.begin(.removeBackground, [photo]))
        try await bench.until { bench.answer != nil }
        let first = try bench.file("one.png"), second = try bench.file("two.png"), last = try bench.file("three.png")
        let outputs = try [first, second, last].map { try #require(MadeFile($0)) }
        try Data("new.png".utf8).write(to: first, options: .atomic)
        try Data("edited".utf8).write(to: second)
        bench.source.perform("stop", on: work.activityID)
        try await bench.end(.made(outputs, summary: "3 cutouts"))
        try await bench.until { !bench.exists(last) }
        #expect(try Data(contentsOf: first) == Data("new.png".utf8))
        #expect(try Data(contentsOf: second) == Data("edited".utf8))
    }

    /// Stop can come just as the last file gets its place.
    @Test func stoppingLateTakesAwayWhatWasMadeAllTheSame() async throws {
        let bench = try Bench(), photo = try bench.file("cat.jpg")
        var result: FileTransformResult?
        let work = try #require(bench.source.begin(.removeBackground, [photo]) { result = $0 })
        try await bench.until { bench.answer != nil }
        bench.source.perform("stop", on: work.activityID)
        #expect(bench.control?.isStopped == true && result == .nothing([]))
        #expect(bench.shown(work.activityID) == nil)
        let made = try bench.file("cat-cutout.png")
        try await bench.end(.made([try #require(MadeFile(made))], summary: "1 KB"))
        try await bench.until { !bench.exists(made) }
        #expect(bench.exists(photo) && bench.shelf.isEmpty)
    }

    /// The next one starts with its own files, and its page tells how much was saved.
    @Test func videosWaitForEachOther() async throws {
        let bench = try Bench(), first = try bench.file("a.mov"), second = try bench.file("b.mov")
        try Data(repeating: 1, count: 1000).write(to: first)
        let one = try #require(bench.source.begin(.makeSmaller, [first])), two = try #require(bench.source.begin(.makeGIF, [second]))
        #expect(bench.shown(one.activityID)?.isWaiting == false && bench.shown(two.activityID)?.title == "Next in line")
        let made = try bench.file("a-small.mp4")
        try Data(repeating: 1, count: 250).write(to: made)
        try await bench.end(.made([try #require(MadeFile(made))], summary: "1 KB to 250 bytes"))
        try await bench.until { bench.shown(one.activityID)?.isDone == true }
        #expect(bench.shown(one.activityID)?.saving == FileSaving(before: 1000, after: 250))
        // Ready to paste into a chat.
        bench.source.perform("copy", on: one.activityID)
        try await bench.until { bench.shown(one.activityID)?.isCopied == true }
        #expect(bench.pasteboard.string(forType: .fileURL) == made.absoluteString && bench.pasteboard.data(forType: .png) == nil)
        try await bench.until { bench.runs == 2 }
        #expect(bench.asked == [[first], [second]] && bench.shown(two.activityID)?.isWaiting == false)
        try await bench.end(.nothing([.failed]))
        try await bench.until { bench.shown(two.activityID)?.isWorking == false }
    }

    /// The shelf is turned off: what runs leaves nothing, what waits never begins, and what is made stays.
    @Test func turningTheShelfOffEndsTheWork() async throws {
        let bench = try Bench(), photo = try bench.file("cat.jpg"), first = try bench.file("a.mov"), second = try bench.file("b.mov")
        let done = try #require(bench.source.begin(.removeBackground, [photo])), cutout = try bench.file("cat-cutout.png")
        try await bench.end(.made([try #require(MadeFile(cutout))], summary: "1 KB"))
        try await bench.until { bench.shown(done.activityID)?.isDone == true }

        var results: [FileTransformResult] = []
        for (kind, file) in [(FileTransformKind.makeSmaller, first), (.makeGIF, second)] { _ = bench.source.begin(kind, [file]) { results.append($0) } }
        try await bench.until { bench.runs == 2 && bench.answer != nil }
        bench.source.stop()
        #expect(bench.control?.isStopped == true && results == [.nothing([]), .nothing([])])
        #expect(bench.controller.model.activities.ranked.isEmpty)
        let late = try bench.file("a-small.mp4")
        try await bench.end(.made([try #require(MadeFile(late))], summary: "1 KB"))
        try await bench.until { !bench.exists(late) }
        #expect(bench.runs == 2 && bench.exists(cutout) && bench.shelf == [cutout.path])

        // On again, the same file can be worked on.
        bench.source.start(ActivityHost(controller: bench.controller))
        let again = try #require(bench.source.begin(.makeSmaller, [first]))
        #expect(again.number > done.number + 2)
        try await bench.until { bench.runs == 3 }
        #expect(bench.shown(again.activityID)?.isWorking == true && bench.shown(again.activityID)?.isWaiting == false)
        bench.source.stop()
        try await bench.end(.nothing([]))
    }

    /// Dragged to another size, the new copy takes the place of the one before, unless that was worked on since.
    @Test func anotherSizeReplacesTheCopy() async throws {
        let bench = try Bench(), clip = try Film(width: 1920, height: 1080, seconds: 1, rate: 60_000_000).write(to: bench.folder.appendingPathComponent("clip.mov"))
        let work = try #require(bench.source.begin(.makeSmaller, [clip])), id = work.activityID
        let first = try bench.file("clip-small.mp4"), second = try bench.file("clip-600kB.mp4")
        try await bench.end(.made([try #require(MadeFile(first))], summary: ""))
        try await bench.until { bench.shown(id)?.isDone == true }
        let sizes = try #require(bench.shown(id)?.sizes)
        #expect(sizes.facts.width == 1920)

        bench.source.resize(id, to: 600_000)
        #expect(bench.shown(id)?.isWorking == true && bench.exists(first))
        // Called off, the first copy is as it was.
        try await bench.until { bench.answer != nil }
        bench.source.perform("stop", on: id)
        #expect(bench.control?.isStopped == true && bench.shown(id)?.made == [first.path])
        try await bench.end(.nothing([]))

        bench.source.resize(id, to: 600_000)
        try await bench.end(.made([try #require(MadeFile(second))], summary: ""))
        // The file goes first, and then its place on the shelf.
        try await bench.until { !bench.exists(first) && bench.shelf == [second.path] }
        #expect(bench.limits == [nil, 600_000, 600_000])
        #expect(bench.shown(id)?.made == [second.path] && bench.exists(clip))
        bench.source.perform("undo", on: id)
        try await bench.until { !bench.exists(second) && bench.shelf.isEmpty }
        #expect(bench.exists(clip))
    }

    @Test func anotherSizeNeedsTheSameOriginal() async throws {
        for replace in [true, false] {
            let bench = try Bench(), clip = try Film(width: 1920, height: 1080, seconds: 1, rate: 60_000_000).write(to: bench.folder.appendingPathComponent("clip.mov"))
            let id = try #require(bench.source.begin(.makeSmaller, [clip])).activityID
            let first = try bench.file("clip-small.mp4")
            try await bench.end(.made([try #require(MadeFile(first))], summary: ""))
            try await bench.until { bench.shown(id)?.sizes != nil }
            try Data("another film".utf8).write(to: clip, options: replace ? .atomic : [])
            bench.source.resize(id, to: 600_000)
            try await bench.until { bench.shown(id)?.remark != nil || bench.answer != nil }
            #expect(bench.runs == 1 && bench.shown(id)?.made == [first.path])
            #expect(bench.exists(first) && bench.shown(id)?.sizes == nil)
            bench.answer?.resume(returning: .nothing([]))
        }
    }

    /// Also from a clipboard history, after something else was copied.
    @Test(arguments: [false, true]) func aCopiedVideoStillPastesAfterResizing(isReplaced: Bool) async throws {
        let bench = try Bench(), clip = try Film(width: 1920, height: 1080, seconds: 1, rate: 60_000_000).write(to: bench.folder.appendingPathComponent("clip.mov"))
        let id = try #require(bench.source.begin(.makeSmaller, [clip])).activityID
        let first = try bench.file("clip-small.mp4"), second = try bench.file("clip-600kB.mp4")
        try await bench.end(.made([try #require(MadeFile(first))], summary: ""))
        try await bench.until { bench.shown(id)?.isDone == true }
        bench.source.perform("copy", on: id)
        try await bench.until { bench.shown(id)?.isCopied == true }
        if isReplaced {
            bench.pasteboard.clearContents()
            bench.pasteboard.setString("Something else", forType: .string)
        }
        bench.source.resize(id, to: 600_000)
        try await bench.end(.made([try #require(MadeFile(second))], summary: ""))
        try await bench.until { bench.shown(id)?.made == [second.path] }
        #expect(bench.pasteboard.string(forType: .fileURL) == (isReplaced ? nil : first.absoluteString))
        #expect(bench.exists(first) && bench.shelf == [first.path, second.path])
        bench.source.perform("undo", on: id)
        try await bench.until { !bench.exists(second) }
        #expect(bench.exists(first))
    }

    @Test func aCopyStaysWhileSomethingIsMadeOfIt() async throws {
        let bench = try Bench(), clip = try Film(width: 1920, height: 1080, seconds: 1, rate: 60_000_000).write(to: bench.folder.appendingPathComponent("clip.mov"))
        let id = try #require(bench.source.begin(.makeSmaller, [clip])).activityID
        let first = try bench.file("clip-small.mp4"), second = try bench.file("clip-600kB.mp4")
        try await bench.end(.made([try #require(MadeFile(first))], summary: ""))
        try await bench.until { bench.shown(id)?.isDone == true }
        bench.source.resize(id, to: 600_000)
        let gif = try #require(bench.source.begin(.makeGIF, [first]))
        try await bench.end(.made([try #require(MadeFile(second))], summary: ""))
        try await bench.until { bench.runs == 3 }
        #expect(bench.shown(id)?.made == [second.path] && bench.shown(gif.activityID)?.isWaiting == false)
        try await bench.end(.nothing([.failed]))
        try await bench.until { bench.shown(gif.activityID)?.isWorking == false }
        #expect(bench.exists(first) && bench.exists(clip))
    }

    @Test func aStopKeyCannotOpenTheLinkThatTookItsPlace() async throws {
        let bench = try Bench()
        var clock: TimeInterval = 100
        bench.controller.uptime = { clock }
        bench.controller.onAction = { [weak bench] id, action in bench?.source.perform(action, on: id) }
        let id = try #require(bench.source.begin(.copyText, [try bench.file("poster.png")])).activityID
        bench.controller.send(.shortcut)
        bench.controller.send(.selectPage(.activity(id)))
        clock += 1
        let code = ReadCode(payload: "https://example.com/menu", isQR: true, area: nil)
        try await bench.end(.read(FileReading(text: "", areas: [], codes: [code])))
        try await bench.until { bench.shown(id)?.isDone == true }
        bench.controller.send(.pressAction(index: 0))
        bench.source.perform("openLink", on: id)
        #expect(bench.opened.isEmpty)
        clock += 0.5
        bench.controller.send(.pressAction(index: 0))
        #expect(bench.opened.map(\.absoluteString) == [code.payload])
    }

    @Test func aButtonThatStaysWhereItIsTakesAQuickPress() async throws {
        let bench = try Bench()
        var clock: TimeInterval = 100
        bench.controller.uptime = { clock }
        let id = try #require(bench.source.begin(.copyText, [try bench.file("guest.png")])).activityID
        bench.controller.send(.shortcut)
        bench.controller.send(.selectPage(.activity(id)))
        let code = ReadCode(payload: "WIFI:S:Guest;P:sample-pass;;", isQR: true, area: nil)
        try await bench.end(.read(FileReading(text: "Password: sample-pass", areas: [], codes: [code])))
        try await bench.until { bench.shown(id)?.isDone == true }
        clock += 0.5
        bench.source.perform("copyText", on: id)
        try await bench.until { bench.shown(id)?.actions.map(\.title) == ["Copy Password"] }
        clock += 0.1
        bench.source.perform("copy", on: id)
        #expect(bench.pasteboard.string(forType: .string) == "sample-pass")
    }

    @Test func whatWasReadIsOnTheClipboardAndALinkOpensOnlyOnAPress() async throws {
        let bench = try Bench()
        let work = try #require(bench.source.begin(.copyText, [try bench.file("poster.png")]))
        let code = ReadCode(payload: "https://example.com/menu", isQR: true, area: PictureArea(x: 0, y: 0, width: 1, height: 1))
        try await bench.end(.read(FileReading(text: "Our menu", areas: [], codes: [code])))
        try await bench.until { bench.shown(work.activityID)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == "Our menu")
        #expect(bench.opened.isEmpty && bench.shelf.isEmpty)
        bench.source.perform("copy", on: work.activityID)
        #expect(bench.pasteboard.string(forType: .string) == "https://example.com/menu")
        #expect(bench.shown(work.activityID)?.actions.last?.title == "Copied")
        bench.source.perform("openLink", on: work.activityID)
        #expect(bench.opened.map(\.absoluteString) == ["https://example.com/menu"])
    }

    @Test func aNetworksPasswordIsCopiedOnAPressAndMarkedAsSecret() async throws {
        let bench = try Bench()
        let work = try #require(bench.source.begin(.copyText, [try bench.file("poster.png")]))
        let code = ReadCode(payload: "WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;", isQR: true, area: PictureArea(x: 0, y: 0, width: 1, height: 1))
        try await bench.end(.read(FileReading(text: "", areas: [], codes: [code])))
        try await bench.until { bench.shown(work.activityID)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == nil)
        bench.source.perform("copy", on: work.activityID)
        #expect(bench.pasteboard.string(forType: .string) == "seagull-42")
        #expect(bench.pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
    }

    @Test func aPrintedPasswordIsConcealedWithThePage() async throws {
        let bench = try Bench()
        let id = try #require(bench.source.begin(.copyText, [try bench.file("guest.pdf")])).activityID
        let code = ReadCode(payload: "WIFI:S:Guest;P:sample-pass;;", isQR: true, area: nil)
        try await bench.end(.read(FileReading(text: "Password: sample-pass", areas: [], codes: [code])))
        try await bench.until { bench.shown(id)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == nil)
        #expect(bench.shown(id)?.actions.map(\.title) == ["Copy Password", "Copy Text"])
        bench.source.perform("copyText", on: id)
        #expect(bench.pasteboard.string(forType: .string) == "Password: sample-pass")
        #expect(bench.pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
    }

    @Test func aSlowReadLeavesANewerCopyAlone() async throws {
        let bench = try Bench()
        let id = try #require(bench.source.begin(.copyText, [try bench.file("scan.pdf")])).activityID
        bench.pasteboard.clearContents()
        bench.pasteboard.setString("Newer", forType: .string)
        try await bench.end(.read(FileReading(text: "Earlier", areas: [], codes: [])))
        try await bench.until { bench.shown(id)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == "Newer")
        #expect(bench.shown(id)?.title.contains("Copied") == false)
        let action = try #require(bench.shown(id)?.actions.first)
        bench.source.perform(action.id, on: id)
        #expect(bench.pasteboard.string(forType: .string) == "Earlier")
        #expect(bench.shown(id)?.title == "Copied 1 word")
    }

    @Test func onlyTheLastReadCanCopyByItself() async throws {
        let bench = try Bench()
        let first = try #require(bench.source.begin(.copyText, [try bench.file("one.pdf")])).activityID
        try await bench.until { bench.answer != nil }
        let reply = try #require(bench.answer)
        bench.answer = nil
        let second = try #require(bench.source.begin(.copyText, [try bench.file("two.pdf")])).activityID
        reply.resume(returning: .read(FileReading(text: "First", areas: [], codes: [])))
        try await bench.until { bench.shown(first)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == nil)
        try await bench.end(.read(FileReading(text: "Second", areas: [], codes: [])))
        try await bench.until { bench.shown(second)?.isDone == true }
        #expect(bench.pasteboard.string(forType: .string) == "Second")
    }

    @Test func aQuickConversionStaysOffTheIsland() async throws {
        let bench = try Bench()
        // On a busy Mac the test itself can take longer than a quick conversion.
        bench.source.after = { _, _ in }
        var quiet = 0
        bench.source.onQuietResult = { quiet += 1 }
        let work = try #require(bench.source.begin(.convertToJPEG, [try bench.file("a.png")]))
        #expect(bench.shown(work.activityID) == nil)
        let made = try bench.file("a.jpg")
        try await bench.end(.made([try #require(MadeFile(made))], summary: "Saved JPEG"))
        try await bench.until { quiet == 1 }
        #expect(bench.shown(work.activityID) == nil && bench.shelf == [made.path])
    }

    /// The shelf holds only so much that is nowhere else.
    @Test func whatFindsNoPlaceIsNotCalledSaved() async throws {
        let bench = try Bench(), photo = try bench.file("a.png")
        bench.source.shelfFolder = bench.folder
        bench.source.keep = { _ in [] }
        var told: [FileTransformResult] = []
        bench.source.begin(.convertToJPEG, [photo]) { told.append($0) }
        let made = try bench.file("a.jpg")
        try await bench.end(.made([try #require(MadeFile(made))], summary: "Saved JPEG"))
        try await bench.until { !told.isEmpty }
        #expect(told == [.nothing([.failed])] && !bench.exists(made) && bench.exists(photo))
    }

    @Test func theTrayOffersWhatFitsWhatIsDragged() throws {
        let bench = try Bench()
        bench.pasteboard.writeObjects([try bench.file("a.jpg") as NSURL, try bench.file("b.heic") as NSURL])
        #expect(DraggedFiles.names(on: bench.pasteboard, within: 2) == ["a.jpg", "b.heic"])
        #expect(TrayAction.fitting(["a.jpg", "b.heic"]).map(\.title) == ["Keep", "Cut Out", "Copy Text", "Optimize", "To PDF", "Zip", "AirDrop", "Mail"])
        #expect(TrayAction.fitting(["scan.pdf"]).map(\.title) == ["Keep", "Copy Text", "Split", "Zip", "AirDrop", "Mail"])
        #expect(TrayAction.fitting(["clip.mov"]).map(\.title) == ["Keep", "Smaller", "GIF", "25 MB", "8 MB", "Sound", "AirDrop", "Mail"])
        #expect(TrayAction.fitting(["old.zip"]).map(\.title) == ["Keep", "Unzip", "AirDrop", "Mail"])
        bench.pasteboard.clearContents()
        #expect(DraggedFiles.names(on: bench.pasteboard).isEmpty)
    }
}
