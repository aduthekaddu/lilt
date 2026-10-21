import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct CaptureSpec: Codable {
    /// x, y, width, height in global display points, top-left origin.
    var rect: [Double]
    var fps: Int?
    /// Capture pixels per point. 1 keeps analysis cheap; 2 matches a Retina panel.
    var scale: Double?
    /// Save every Nth complete frame as PNG; 0 saves none.
    var saveEvery: Int?
    var threshold: Int?
}

/// Streams one screen region with ScreenCaptureKit and records the island outline for every
/// frame the window server delivers. ScreenCaptureKit only delivers frames when pixels change,
/// so a gap in the log means the region was static.
final class RegionRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let spec: CaptureSpec
    let outDir: URL
    private let rect: CGRect
    private let scale: Double
    private let detector: IslandDetector
    private let queue = DispatchQueue(label: "probe.capture", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "probe.write", qos: .utility)
    private let analysisQueue = DispatchQueue(label: "probe.analysis", qos: .userInitiated)
    private var stream: SCStream?
    private var rows: [String] = ["t,display_t,frame,min_x,min_y,max_x,max_y,width,height,pixels,bottom_w0,bottom_w1,bottom_w2,bottom_w4,bottom_w8,bottom_w12"]
    private var frameIndex = 0
    private var savedIndex = 0
    private(set) var startTime: Double = 0
    private let lock = NSLock()

    /// Throws for a malformed region instead of trapping; `ScenarioRunner.problems(in:)` refuses
    /// such a scenario before any input, so this is a second line of defence.
    init(spec: CaptureSpec, outDir: URL, startTime: Double) throws {
        let problems = ScenarioRunner.problems(in: spec)
        guard problems.isEmpty else { throw ProbeError.message(problems.joined(separator: "; ")) }
        self.spec = spec
        self.outDir = outDir
        self.startTime = startTime
        rect = CGRect(x: spec.rect[0], y: spec.rect[1], width: spec.rect[2], height: spec.rect[3])
        scale = spec.scale ?? 1
        let notchCenterX = (NSScreenGeometry.notchCenterX ?? (spec.rect[0] + spec.rect[2] / 2)) - spec.rect[0]
        detector = IslandDetector(threshold: UInt8(spec.threshold ?? 10), seedX: Int(notchCenterX * (spec.scale ?? 1)))
        super.init()
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw ProbeError.message("no display available to capture")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int(rect.width * scale)
        config.height = Int(rect.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(spec.fps ?? 60))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.queueDepth = 8
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        queue.sync {}
        analysisQueue.sync {}
        writeQueue.sync {}
        let text = lock.withLock { rows.joined(separator: "\n") + "\n" }
        try? text.write(to: outDir.appendingPathComponent("frames.csv"), atomically: true, encoding: .utf8)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        FileHandle.standardError.write("capture stopped: \(error)\n".data(using: .utf8)!)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let statusRaw = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw), status == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let displayTime = (info[.displayTime] as? UInt64).map(Clock.seconds(fromMach:)) ?? Clock.now()
        frameIndex += 1
        // Copy the pixels and return at once: analysing inside this callback makes
        // ScreenCaptureKit drop frames, which would read as dropped frames in the app.
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = CVPixelBufferGetBaseAddress(pixelBuffer).map { Data(bytes: $0, count: bytesPerRow * height) }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        guard let bytes else { return }
        let index = frameIndex
        analysisQueue.async { [self] in
            analyze(bytes: bytes, width: width, height: height, bytesPerRow: bytesPerRow, displayTime: displayTime, index: index)
        }
    }

    private func analyze(bytes: Data, width: Int, height: Int, bytesPerRow: Int, displayTime: Double, index frameIndex: Int) {
        let t = displayTime - startTime
        let box = bytes.withUnsafeBytes { raw in
            detector.detect(base: raw.bindMemory(to: UInt8.self).baseAddress!, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        var row = String(format: "%.5f,%.5f,%d", t, displayTime, frameIndex)
        if let b = box {
            let s = scale
            row += String(format: ",%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%d", Double(b.minX) / s, Double(b.minY) / s, Double(b.maxX + 1) / s, Double(b.maxY + 1) / s, Double(b.width) / s, Double(b.height) / s, b.pixelCount)
            row += "," + b.bottomWidths.map { String(format: "%.1f", Double($0) / s) }.joined(separator: ",")
        } else {
            row += ",,,,,0,0,0,,,,,,"
        }
        lock.withLock { rows.append(row) }

        let every = spec.saveEvery ?? 0
        if every > 0, frameIndex % every == 0, let image = Self.makeImage(bytes: bytes, width: width, height: height, bytesPerRow: bytesPerRow) {
            savedIndex += 1
            let name = String(format: "f%05d_t%06.0fms.png", frameIndex, t * 1000)
            let url = outDir.appendingPathComponent("frames").appendingPathComponent(name)
            writeQueue.async { Self.writePNG(image, to: url) }
        }
    }

    static func makeImage(bytes: Data, width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func writePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

enum NSScreenGeometry {
    /// Center of the hardware notch in global top-left points, when the main screen has one.
    static var notchCenterX: Double? {
        guard let screen = NSScreen.screens.first, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        return Double(left.maxX + (right.minX - left.maxX) / 2)
    }
}

enum ProbeError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self { case .message(let m): return m }
    }
}

import AppKit
