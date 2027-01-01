import AppKit
import AVFoundation
import LiltCore
import PDFKit
import Testing
@testable import Lilt

/// Videos, sounds and PDFs on real files, with the Mac's own encoders.
@MainActor
@Suite("Smaller videos, GIFs and single pages", .serialized)
struct MediaActionTests {
    private final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-media-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
    }

    private func made(_ kind: FileTransformKind, _ url: URL) async throws -> URL {
        let result = await FileTransformer.run(kind, on: [url])
        guard case .made(let urls, _, _) = result else { throw Unexpected(result: result) }
        return urls[0].url
    }

    private struct Unexpected: Error { let result: FileTransformResult }

    private func size(_ url: URL) throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) }

    @Test func aVideoGetsSmallerAndStaysUprightAndWhole() async throws {
        let folder = try Folder()
        let clip = try Film(width: 1280, height: 720, seconds: 3, rate: 24_000_000, isTurned: true).write(to: folder.url.appendingPathComponent("clip.mov"))
        let before = try Data(contentsOf: clip)
        let small = try await made(.makeSmaller, clip)
        #expect(folder.names == ["clip-small.mp4", "clip.mov"])
        #expect(try Data(contentsOf: clip) == before)
        #expect(try size(small) < before.count / 2)
        let facts = try #require(MediaShrinker.facts(small)).facts
        #expect(facts.width == 720 && facts.height == 1280 && facts.hasSound)
        #expect(abs(facts.duration - 3) < 0.15)
        // The band that is on top of the drawn frame is on its right once the film is turned.
        let poster = try #require(MediaShrinker.poster(small, side: 640))
        let rep = NSBitmapImageRep(cgImage: poster)
        let band = try #require(rep.colorAt(x: poster.width - 20, y: poster.height / 2)?.usingColorSpace(.sRGB))
        #expect(band.redComponent > 0.8 && band.blueComponent < 0.4)
    }

    @Test func aVideoThatIsSmallAlreadyIsNotMadeAgain() async throws {
        let folder = try Folder()
        let clip = try Film(width: 640, height: 360, seconds: 3, rate: 100_000, isStill: true).write(to: folder.url.appendingPathComponent("clip.mov"))
        #expect(await FileTransformer.run(.makeSmaller, on: [clip]) == .nothing([.small]))
        #expect(folder.names == ["clip.mov"])
    }

    @Test func aVideoFitsInWhatWasAskedFor() async throws {
        let folder = try Folder()
        let clip = try Film(width: 1920, height: 1080, seconds: 4, rate: 60_000_000).write(to: folder.url.appendingPathComponent("clip.mov"))
        try #require(try size(clip) > 8_000_000)
        #expect(try size(await made(.fit8MB, clip)) <= 8_000_000)
        #expect(folder.names == ["clip-8MB.mp4", "clip.mov"])
        #expect(await FileTransformer.run(.fit8MB, on: [folder.url.appendingPathComponent("clip-8MB.mp4")]) == .nothing([.small]))
    }

    @Test func aSizeChosenByHandIsKeptTo() async throws {
        let folder = try Folder()
        let clip = try Film(width: 1920, height: 1080, seconds: 3, rate: 60_000_000).write(to: folder.url.appendingPathComponent("clip.mov"))
        let facts = try #require(MediaShrinker.facts(clip)).facts, sizes = try #require(SizeChoice(facts))
        for bytes in [sizes.smallest, sizes.bytes(at: 0.5), sizes.largest] {
            let result = await FileTransformer.run(.makeSmaller, on: [clip], limit: bytes)
            // Where everything moves there may be no copy that small. Then it says so.
            if bytes == sizes.smallest, result == .nothing([.tooLong]) { continue }
            guard case .made(let made, _, _) = result else {
                Issue.record("nothing at \(bytes)")
                continue
            }
            #expect(try size(made[0].url) <= bytes)
        }
    }

    /// So much moves in it that the encoder needs more than it is told to take.
    @Test func whatComesOutTooLargeIsWrittenAgain() async throws {
        let folder = try Folder(), limit: Int64 = 150_000
        let clip = try Film(width: 1920, height: 1080, seconds: 2, rate: 60_000_000).write(to: folder.url.appendingPathComponent("clip.mov"))
        let (asset, facts) = try #require(MediaShrinker.facts(clip)), file = folder.url.appendingPathComponent("again.mp4")
        var plan = try #require(MediaPlan.fitting(facts, in: limit)), sizes: [Int64] = []
        for _ in 0..<3 where sizes.last.map({ $0 > limit }) ?? true {
            #expect(MediaShrinker.write(asset, plan, to: file, control: FileWorkControl()) { _ in })
            sizes.append(Int64(try size(file)))
            plan = plan.tighter(sizes[sizes.count - 1], for: limit, duration: facts.duration)
        }
        #expect(sizes[sizes.count - 1] <= limit, "\(sizes)")
    }

    /// Where the sound goes on longer, the copy must not end on black.
    @Test func thePictureDoesNotEndOnBlack() async throws {
        let folder = try Folder()
        let clip = try Film(width: 640, height: 360, seconds: 1, rate: 4_000_000, longerSound: 0.5).write(to: folder.url.appendingPathComponent("clip.mov"))
        let small = try await made(.makeSmaller, clip), gif = try await made(.makeGIF, clip)
        let picture = try #require(try await AVURLAsset(url: small).loadTracks(withMediaType: .video).first)
        #expect(try await picture.load(.timeRange).end.seconds < 1.1)
        #expect(abs(try #require(MediaShrinker.facts(small)).facts.duration - 1.5) < 0.15)
        let frames = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil)), last = CGImageSourceGetCount(frames) - 1
        let frame = NSBitmapImageRep(cgImage: try #require(CGImageSourceCreateImageAtIndex(frames, last, nil)))
        let colour = try #require(frame.colorAt(x: 5, y: 200)?.usingColorSpace(.sRGB))
        #expect(last == 24 && colour.blueComponent > 0.4)
    }

    @Test func aGIFPlaysAndTheSoundStandsAlone() async throws {
        let folder = try Folder()
        let clip = try Film(width: 640, height: 360, seconds: 2, rate: 4_000_000).write(to: folder.url.appendingPathComponent("clip.mov"))
        let gif = try await made(.makeGIF, clip)
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 33)
        let loop = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect(loop?[kCGImagePropertyGIFLoopCount] as? Int == 0)
        let sound = try #require(MediaShrinker.facts(try await made(.saveSound, clip))).facts
        #expect(!sound.hasPicture && sound.hasSound && abs(sound.duration - 2) < 0.15)
        #expect(folder.names == ["clip.gif", "clip.m4a", "clip.mov"])

        let silent = try Film(width: 320, height: 180, seconds: 1, rate: 500_000, hasSound: false).write(to: folder.url.appendingPathComponent("silent.mov"))
        #expect(await FileTransformer.run(.saveSound, on: [silent]) == .nothing([.noSound]))
    }

    @Test(arguments: [FileTransformKind.makeSmaller, .makeGIF, .saveSound]) func aStoppedVideoLeavesNothing(kind: FileTransformKind) async throws {
        let folder = try Folder()
        let clip = try Film(width: 1280, height: 720, seconds: 3, rate: 24_000_000).write(to: folder.url.appendingPathComponent("clip.mov"))
        let stopper = Stopper()
        let control = FileWorkControl { share in if share > 0.1 { stopper.control?.stop() } }
        stopper.control = control
        #expect(await FileTransformer.run(kind, on: [clip], control: control) == .nothing([]))
        #expect(folder.names == ["clip.mov"])
    }

    private final class Stopper: @unchecked Sendable { weak var control: FileWorkControl? }

    @Test func whatDoesNotPlaySaysSo() async throws {
        let folder = try Folder(), torn = folder.url.appendingPathComponent("torn.mp4")
        try Data(repeating: 7, count: 5000).write(to: torn)
        for kind in [FileTransformKind.makeSmaller, .fit8MB, .makeGIF, .saveSound] { #expect(await FileTransformer.run(kind, on: [torn]) == .nothing([.failed])) }
        #expect(folder.names == ["torn.mp4"])
    }

    @Test func aPDFComesApartIntoItsPages() async throws {
        let folder = try Folder(), document = PDFDocument()
        for page in 0..<12 { document.insert(try #require(PDFPage(image: page == 10 ? FilePicture.poster : FilePicture.letter)), at: page) }
        let report = folder.url.appendingPathComponent("Report.pdf")
        try #require(document.write(to: report))
        let pages = try await made(.splitPDF, report)
        #expect(pages.hasDirectoryPath && folder.names == ["Report pages", "Report.pdf"])
        let names = try FileManager.default.contentsOfDirectory(atPath: pages.path).sorted()
        #expect(names.count == 12 && names.first == "Report 01.pdf" && names.last == "Report 12.pdf")
        let eleventh = try #require(PDFDocument(url: pages.appendingPathComponent("Report 11.pdf")))
        #expect(eleventh.pageCount == 1 && eleventh.page(at: 0)?.bounds(for: .mediaBox).size == FilePicture.poster.size)
        #expect(await FileTransformer.run(.splitPDF, on: [pages.appendingPathComponent("Report 11.pdf")]) == .nothing([.onePage]))
    }
}

/// A film that is drawn frame by frame: dots that wander over blue with a yellow band on top, and a tone.
struct Film {
    var width: Int
    var height: Int
    var seconds: Double
    /// Bits per second.
    var rate: Int
    var isTurned = false
    var isStill = false
    var hasSound = true
    /// Seconds that the sound goes on without a picture.
    var longerSound = 0.0
    private static let fps = 30, sampleRate = 44_100

    func write(to url: URL) throws -> URL {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: rate],
        ])
        if isTurned { picture.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
        writer.add(picture)
        if hasSound { writer.add(sound) }
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        feed(picture, as: "picture", count: Int(seconds * Double(Self.fps)), group) { index in
            guard let pool = frames.pixelBufferPool, let buffer = draw(isStill ? 0 : index, in: pool) else { return }
            frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(Self.fps)))
        }
        if hasSound { feed(sound, as: "sound", count: Int((seconds + longerSound) * 10), group) { index in if let tone = tone(index) { sound.append(tone) } } }
        group.wait()
        let isDone = DispatchSemaphore(value: 0)
        writer.finishWriting { isDone.signal() }
        isDone.wait()
        try #require(writer.status == .completed)
        return url
    }

    private func feed(_ input: AVAssetWriterInput, as name: String, count: Int, _ group: DispatchGroup, _ append: @escaping (Int) -> Void) {
        group.enter()
        var index = 0
        input.requestMediaDataWhenReady(on: DispatchQueue(label: name)) {
            while input.isReadyForMoreMediaData {
                guard index < count else {
                    input.markAsFinished()
                    group.leave()
                    return
                }
                autoreleasepool { append(index) }
                index += 1
            }
        }
    }

    private func draw(_ index: Int, in pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let size = CGSize(width: width, height: height), time = Double(index) / Double(Self.fps)
        context.setFillColor(CGColor(srgbRed: 0.16, green: 0.35, blue: 0.62, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for dot in 0..<160 {
            let turn = Double(dot) * 2.4 + time * (0.4 + Double(dot % 7) / 7), reach = 0.42 * Double(dot) / 160
            context.setFillColor(CGColor(srgbRed: Double(dot % 11) / 11, green: Double(dot % 5) / 5, blue: Double(dot % 3) / 3, alpha: 1))
            context.fillEllipse(in: CGRect(x: size.width * (0.5 + reach * cos(turn)), y: size.height * (0.4 + reach * sin(turn * 1.1)), width: size.width / 26, height: size.width / 26))
        }
        context.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: size.height * 0.88, width: size.width, height: size.height * 0.12))
        return buffer
    }

    /// A tenth of a second of it.
    private func tone(_ index: Int) -> CMSampleBuffer? {
        let count = Self.sampleRate / 10
        var samples = [Int16](repeating: 0, count: count * 2)
        for sample in 0..<count {
            let value = Int16(8000 * sin(Double(index * count + sample) * 440 * 2 * .pi / Double(Self.sampleRate)))
            samples[2 * sample] = value
            samples[2 * sample + 1] = value
        }
        var kind = AudioStreamBasicDescription(mSampleRate: Double(Self.sampleRate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, buffer: CMSampleBuffer?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &kind, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 4,
                                           flags: 0, blockBufferOut: &block)
        guard let format, let block else { return nil }
        samples.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { _ = CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 4) }
        }
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(index * count), timescale: CMTimeScale(Self.sampleRate)),
                                                             packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer
    }
}
