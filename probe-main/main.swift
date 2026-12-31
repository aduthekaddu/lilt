import VideoToolbox
import AVFoundation
import AppKit
import LiltCore
setbuf(stdout, nil)
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

/// A film of a moving picture with a tone, drawn frame by frame.
func film(_ name: String, _ width: Int, _ height: Int, fps: Int, seconds: Double, rate: Int, turned: Bool = false, hdr: Bool = false, noise: Bool = true) -> URL {
    let url = out.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
    var compression: [String: Any] = [AVVideoAverageBitRateKey: rate]
    if hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
    var settings: [String: Any] = [AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCompressionPropertiesKey: compression]
    settings[AVVideoCodecKey] = hdr ? AVVideoCodecType.hevc : AVVideoCodecType.h264
    if hdr { settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020] }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    if turned { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000])
    writer.add(input); writer.add(audio)
    writer.startWriting(); writer.startSession(atSourceTime: .zero)
    let space = hdr ? CGColorSpace(name: CGColorSpace.itur_2100_HLG)! : CGColorSpace(name: CGColorSpace.sRGB)!
    let group = DispatchGroup(); group.enter(); group.enter()
    var frame = 0
    let total = Int(seconds * Double(fps))
    input.requestMediaDataWhenReady(on: DispatchQueue(label: "v")) {
        while input.isReadyForMoreMediaData {
            guard frame < total else { input.markAsFinished(); group.leave(); return }
            autoreleasepool {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
                CVPixelBufferLockBaseAddress(buffer!, [])
                let info = hdr ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue : CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: width, height: height, bitsPerComponent: hdr ? 16 : 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: space, bitmapInfo: info)!
                let t = Double(frame) / Double(fps), w = CGFloat(width), h = CGFloat(height)
                c.setFillColor(CGColor(srgbRed: 0.16, green: 0.35, blue: 0.55, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
                if noise { for i in 0..<140 { let a = Double(i) * 2.399 + t * (0.3 + Double(i % 7) / 9); c.setFillColor(CGColor(srgbRed: Double(i % 11) / 11, green: Double(i % 5) / 5, blue: Double(i % 3) / 3, alpha: 0.8)); c.fillEllipse(in: CGRect(x: w * (0.5 + 0.45 * cos(a) * Double(i) / 140) - 30, y: h * (0.5 + 0.45 * sin(a * 1.1) * Double(i) / 140) - 30, width: w / 28, height: w / 28)) } }
                c.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.2, alpha: 1)); c.fill(CGRect(x: w * 0.05, y: h * 0.85, width: w * 0.2, height: h * 0.1))
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                ("Top left  \(String(format: "%.1f", t))" as NSString).draw(at: NSPoint(x: w * 0.06, y: h * 0.87), withAttributes: [.font: NSFont.boldSystemFont(ofSize: h * 0.05)])
                CVPixelBufferUnlockBaseAddress(buffer!, [])
                adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
            }
            frame += 1
        }
    }
    var at = 0
    audio.requestMediaDataWhenReady(on: DispatchQueue(label: "a")) {
        while audio.isReadyForMoreMediaData {
            guard at < Int(seconds * 44100) else { audio.markAsFinished(); group.leave(); return }
            let n = 4410
            var pcm = [Int16](repeating: 0, count: n * 2)
            for i in 0..<n { let v = Int16(8000 * sin(Double(at + i) * 440 * 2 * .pi / 44100)); pcm[2 * i] = v; pcm[2 * i + 1] = v }
            var d = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
            var format: CMAudioFormatDescription?, block: CMBlockBuffer?, sample: CMSampleBuffer?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 4, flags: 0, blockBufferOut: &block)
            pcm.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n * 4) }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 44100), packetDescriptions: nil, sampleBufferOut: &sample)
            audio.append(sample!); at += n
        }
    }
    group.wait()
    let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait()
    print("made", name, writer.status.rawValue, writer.error as Any, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    return url
}

func size(_ u: URL) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0) }
func still(_ u: URL, _ name: String) { if let p = MediaShrinker.poster(u, side: 700) { let r = NSBitmapImageRep(cgImage: p); try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.write(to: out.appendingPathComponent(name + ".jpg")) } }

let films = [film("screen.mov", 3024, 1964, fps: 60, seconds: 6, rate: 45_000_000), film("upright.mov", 1920, 1080, fps: 30, seconds: 8, rate: 20_000_000, turned: true), film("hdr.mov", 1920, 1080, fps: 30, seconds: 4, rate: 20_000_000, hdr: true)]
for url in films {
    let start = Date()
    guard let (asset, facts) = MediaShrinker.facts(url) else { print("no facts", url); continue }
    print("facts", url.lastPathComponent, facts, Date().timeIntervalSince(start))
    still(url, url.lastPathComponent + "-before")
    for (label, plan, limit) in [("smaller", MediaPlan.smaller(facts), nil as Int64?), ("8MB", MediaPlan.fitting(facts, in: 8_000_000), 8_000_000), ("2MB", MediaPlan.fitting(facts, in: 2_000_000), 2_000_000)] {
        guard let plan else { print("no plan", label); continue }
        let file = out.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(label).mp4"), t = Date(); var last = 0.0, steps = 0
        let ok = MediaShrinker.write(asset, plan, to: file, control: FileWorkControl()) { if $0 > last { last = $0; steps += 1 } }
        print(" ", label, ok, "plan", plan.width, plan.height, plan.frameRate, Int(plan.videoRate), "size", size(file), "wanted", Int((plan.videoRate + plan.audioRate) * facts.duration / 8), limit.map { size(file) <= $0 } as Any, String(format: "%.1fs", Date().timeIntervalSince(t)), "progress", last, steps)
        if let after = MediaShrinker.facts(file) { print("    after", after.facts) }
        still(file, file.lastPathComponent)
        try? FileManager.default.removeItem(at: file)
    }
    if let plan = GIFPlan(facts) {
        let file = out.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent).gif"), t = Date()
        var drawn = 0.0, u = rusage(); getrusage(RUSAGE_SELF, &u); let before = u.ru_maxrss
        let ok = MediaShrinker.writeGIF(asset, plan, to: file, control: FileWorkControl()) { _ in drawn = Date().timeIntervalSince(t) }
        getrusage(RUSAGE_SELF, &u)
        let count = CGImageSourceCreateWithURL(file as CFURL, nil).map(CGImageSourceGetCount) ?? 0
        print("  gif", ok, plan, count, size(file), String(format: "drawn %.1fs whole %.1fs", drawn, Date().timeIntervalSince(t)), "most memory MB", before >> 20, u.ru_maxrss >> 20)
        if url.lastPathComponent != "upright.mov" { try? FileManager.default.removeItem(at: file) }
    }
}
// Stopped halfway.
if let (asset, facts) = MediaShrinker.facts(films[0]), let plan = MediaPlan.smaller(facts) {
    let control = FileWorkControl(), t = Date(), file = out.appendingPathComponent("stopped.mp4")
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { control.stop() }
    print("stopped", MediaShrinker.write(asset, plan, to: file, control: control) { _ in }, Date().timeIntervalSince(t), FileManager.default.fileExists(atPath: file.path))
}
for f in films { try? FileManager.default.removeItem(at: f) }
