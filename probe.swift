import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import Vision

setbuf(stdout, nil)
let out = URL(fileURLWithPath: CommandLine.arguments[1]), photos = URL(fileURLWithPath: CommandLine.arguments[2])
let context = CIContext(options: [.cacheIntermediates: false])
func load(_ url: URL) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(s, 0, nil)
}
func save(_ image: CIImage, _ name: String) {
    guard let cg = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { print("no cg", name); return }
    let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
}
print("os", ProcessInfo.processInfo.operatingSystemVersionString)
print("writes webp:", (CGImageDestinationCopyTypeIdentifiers() as! [String]).filter { $0.contains("webp") || $0.contains("avif") || $0.contains("heic") || $0.contains("gif") || $0.contains("jxl") || $0.contains("jpeg-xl") })
var list: CFArray?
VTCopyVideoEncoderList(nil, &list)
for e in (list as? [[CFString: Any]]) ?? [] where "\(e[kVTVideoEncoderList_EncoderName] ?? "")".contains("264") || "\(e[kVTVideoEncoderList_EncoderName] ?? "")".contains("HEVC") {
    print("encoder", e[kVTVideoEncoderList_EncoderName] ?? "", "hw:", e[kVTVideoEncoderList_IsHardwareAccelerated] ?? "no")
}
let files = (try? FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil))?.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
for (i, file) in files.enumerated() {
    guard let cg = load(file) else { continue }
    let name = file.deletingPathExtension().lastPathComponent
    for cpu in i == 0 ? [false, true] : [false] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        if cpu, let all = try? request.supportedComputeStageDevices[.main], let device = all.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(device, for: .main) }
        if i == 0, let all = try? request.supportedComputeStageDevices { print("devices", all) }
        let handler = VNImageRequestHandler(cgImage: cg)
        let start = Date()
        do {
            try handler.perform([request])
            guard let result = request.results?.first else { print(name, cpu ? "cpu" : "", "no subject", Date().timeIntervalSince(start)); continue }
            let mask = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
            let masked = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
            print(name, cpu ? "cpu" : "", cg.width, "x", cg.height, "instances", result.allInstances.count, "raw mask", CVPixelBufferGetWidth(result.instanceMask), "scaled", CVPixelBufferGetWidth(mask), CVPixelBufferGetPixelFormatType(mask), "masked fmt", CVPixelBufferGetPixelFormatType(masked), String(format: "%.2fs", Date().timeIntervalSince(start)))
            guard !cpu else { continue }
            let extent = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            let picture = CIImage(cgImage: cg), m = CIImage(cvPixelBuffer: mask)
            save(m, "\(name)-mask.png")
            let checker = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.6)).cropped(to: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = picture; blend.maskImage = m; blend.backgroundImage = checker
            save(blend.outputImage!.cropped(to: extent), "\(name)-blend.png")
            save(CIImage(cvPixelBuffer: masked).composited(over: checker).cropped(to: extent), "\(name)-apple.png")
        } catch { print(name, cpu ? "cpu" : "", "FAILED", error) }
    }
}
// Text
for file in files where file.lastPathComponent.hasPrefix("text") {
    guard let cg = load(file) else { continue }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    request.usesLanguageCorrection = true
    let start = Date()
    do {
        try VNImageRequestHandler(cgImage: cg).perform([request])
        print("== text", file.lastPathComponent, cg.width, cg.height, String(format: "%.2fs", Date().timeIntervalSince(start)))
        for o in request.results ?? [] { print("  ", o.topCandidates(1).first?.string ?? "", o.confidence, o.boundingBox) }
    } catch { print("text FAILED", error) }
}
do {
    let r = VNRecognizeTextRequest()
    print("languages", try r.supportedRecognitionLanguages())
    let q = CIFilter.qrCodeGenerator(); q.message = Data("https://example.com/menu?table=4".utf8)
    let image = q.outputImage!.transformed(by: .init(scaleX: 8, y: 8))
    let b = VNDetectBarcodesRequest()
    try VNImageRequestHandler(ciImage: image).perform([b])
    print("codes", (b.results ?? []).map { ($0.symbology.rawValue, $0.payloadStringValue ?? "nil") }, try VNDetectBarcodesRequest().supportedSymbologies().count)
} catch { print("codes FAILED", error) }
