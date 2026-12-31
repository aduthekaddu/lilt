import AppKit
import Foundation
import ImageIO
import IOKit.pwr_mgt
import LiltCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Lilt

@Suite("Native file transforms and Stay Awake integration")
struct FileTransformerAndAwakeTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lilt-transform-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSampleImage(to url: URL, type: UTType, width: Int = 64, height: Int = 64,
                                  withAlpha: Bool = false, includeEXIF: Bool = false) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = withAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo))
        ctx.setFillColor(red: 0.25, green: 0.55, blue: 0.95, alpha: withAlpha ? 0.6 : 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if includeEXIF {
            props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: "secret-camera-note"]
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 37.7749, kCGImagePropertyGPSLongitude: 122.4194]
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func convertsAndStripsEXIFAndGPSMetadataFromImages() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("shot.jpg")
        try writeSampleImage(to: source, type: .jpeg, withAlpha: false, includeEXIF: true)

        // Confirm EXIF/GPS were written on the input fixture first.
        let srcRef = try #require(CGImageSourceCreateWithURL(source as CFURL, nil))
        let srcProps = CGImageSourceCopyPropertiesAtIndex(srcRef, 0, nil) as? [CFString: Any]
        #expect(srcProps?[kCGImagePropertyGPSDictionary] != nil)

        // Strip metadata and verify GPS/EXIF dictionaries are gone.
        let cleaned = try #require(await FileTransformer.run(.stripMetadata, on: [source]))
        #expect(cleaned.outputs.count == 1)
        let outURL = cleaned.outputs[0]
        #expect(FileManager.default.fileExists(atPath: outURL.path))
        let outRef = try #require(CGImageSourceCreateWithURL(outURL as CFURL, nil))
        let outProps = CGImageSourceCopyPropertiesAtIndex(outRef, 0, nil) as? [CFString: Any]
        #expect(outProps?[kCGImagePropertyGPSDictionary] == nil)
        let outExif = outProps?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(outExif?[kCGImagePropertyExifUserComment] == nil)

        // Convert to PNG and optimize opaque JPEG.
        let png = try #require(await FileTransformer.run(.convertToPNG, on: [source]))
        #expect(png.outputs.first?.pathExtension.lowercased() == "png")

        let optimized = try #require(await FileTransformer.run(.optimizeImage, on: [source]))
        #expect(optimized.outputs.first?.pathExtension.lowercased() == "jpg")
    }

    @Test func mergesImagesAndPDFsIntoOnePDFDocument() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let img1 = dir.appendingPathComponent("page1.png")
        let img2 = dir.appendingPathComponent("page2.png")
        try writeSampleImage(to: img1, type: .png, width: 120, height: 120)
        try writeSampleImage(to: img2, type: .png, width: 120, height: 120)

        let firstMerge = try #require(await FileTransformer.run(.mergePDF, on: [img1, img2]))
        let mergedURL = try #require(firstMerge.outputs.first)
        let doc = try #require(PDFDocument(url: mergedURL))
        #expect(doc.pageCount == 2)
        #expect(firstMerge.summary == "2 pages")

        // Merging a 2-page PDF + another image produces a 3-page PDF without clobbering.
        let secondMerge = try #require(await FileTransformer.run(.mergePDF, on: [mergedURL, img1]))
        let secondURL = try #require(secondMerge.outputs.first)
        #expect(secondURL != mergedURL)
        #expect(PDFDocument(url: secondURL)?.pageCount == 3)
    }

    @Test func compressesAndExtractsZipArchivesNonDestructively() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let note = dir.appendingPathComponent("hello.txt")
        try Data("hello from lilt transform".utf8).write(to: note)

        let zipped = try #require(await FileTransformer.run(.compress, on: [note]))
        let zipURL = try #require(zipped.outputs.first)
        #expect(zipURL.pathExtension == "zip")

        // Move zip into a fresh folder and extract it.
        let extractParent = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: extractParent, withIntermediateDirectories: true)
        let movedZip = extractParent.appendingPathComponent("bundle.zip")
        try FileManager.default.moveItem(at: zipURL, to: movedZip)

        let extracted = try #require(await FileTransformer.run(.extractArchive, on: [movedZip]))
        let extractedURL = try #require(extracted.outputs.first)
        #expect(FileManager.default.fileExists(atPath: extractedURL.path))
        let content = try String(contentsOf: extractedURL, encoding: .utf8)
        #expect(content == "hello from lilt transform")
    }

    @MainActor
    @Test func keepAwakeSourceAcquiresAndReleasesInjectedAssertion() {
        var acquires = 0
        var releases: [IOPMAssertionID] = []
        var activeEvents: [Bool] = []

        let controller = IslandController(notch: .simulated(menuBarHeight: 24),
                                          behavior: IslandBehavior(haptics: false),
                                          motion: MotionSystem())
        let host = ActivityHost(controller: controller)
        let source = KeepAwakeSource(
            acquireAssertion: {
                acquires += 1
                return IOPMAssertionID(42)
            },
            releaseAssertion: { id in
                releases.append(id)
            }
        )
        source.onActiveChange = { activeEvents.append($0) }
        source.start(host)

        source.toggle(defaultDuration: 1800)
        #expect(source.isActive)
        #expect(acquires == 1)
        #expect(releases.isEmpty)
        #expect(activeEvents == [true])
        #expect(controller.model.activities[KeepAwakeLedger.activityID] != nil)

        source.perform(KeepAwakeLedger.stopActionID, on: KeepAwakeLedger.activityID)
        #expect(!source.isActive)
        #expect(releases == [IOPMAssertionID(42)])
        #expect(activeEvents == [true, false])
        #expect(controller.model.activities[KeepAwakeLedger.activityID] == nil)

        source.stop()
    }

    @Test func optimizeRefusesToFlattenAnimatedGIF() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let gifURL = dir.appendingPathComponent("loop.gif")
        let dest = try #require(CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for shade in [CGFloat(0.2), CGFloat(0.8)] {
            let ctx = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 16 * 4, space: colorSpace,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(red: shade, green: 0.4, blue: 0.9, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            let frame = try #require(ctx.makeImage())
            CGImageDestinationAddImage(dest, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))

        let result = await FileTransformer.run(.optimizeImage, on: [gifURL])
        #expect(result == nil)
    }

    @Test func extractArchivePreservesHiddenFilesAlongsideVisibleEntries() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = dir.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try Data("docs".utf8).write(to: payload.appendingPathComponent("README.md"))
        try Data("API_MODE=local".utf8).write(to: payload.appendingPathComponent(".env"))

        let archive = dir.appendingPathComponent("bundle.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: FileCompressor.ditto)
        zipProc.arguments = ["-c", "-k", payload.path, archive.path]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        let extracted = try #require(await FileTransformer.run(.extractArchive, on: [archive]))
        let outDir = try #require(extracted.outputs.first)
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("README.md").path))
        #expect(FileManager.default.fileExists(atPath: outDir.appendingPathComponent(".env").path))
    }

    @MainActor
    @Test func missingCachedImageDoesNotClearPasteboardWhenCopied() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storageDir = dir.appendingPathComponent("storage", isDirectory: true)
        let imageDir = dir.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imageDir, withIntermediateDirectories: true)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let controller = IslandController(notch: .simulated(menuBarHeight: 24),
                                          behavior: IslandBehavior(haptics: false),
                                          motion: MotionSystem())
        let host = ActivityHost(controller: controller)
        let source = ClipboardSource(pasteboard: pb, storageDirectory: storageDir, imageDirectory: imageDir)
        source.start(host)
        defer { source.stop() }

        // Capture a real PNG into history, then remove the cached PNG file to simulate cache eviction.
        let pngURL = dir.appendingPathComponent("sample.png")
        try writeSampleImage(to: pngURL, type: .png, width: 16, height: 16)
        let pngData = try Data(contentsOf: pngURL)
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        source.refreshNow()

        let imageItem = try #require(source.content.items.first)
        try FileManager.default.removeItem(atPath: imageItem.text)

        // Put fresh text on the pasteboard, then click the missing image card: pasteboard must remain intact.
        pb.clearContents()
        pb.setString("keep-current-clip", forType: .string)
        let copied = source.copy(imageItem.id)
        #expect(!copied)
        #expect(pb.string(forType: .string) == "keep-current-clip")
    }
}
