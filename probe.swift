import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
import Vision
import PDFKit

setbuf(stdout, nil)
let out = URL(fileURLWithPath: CommandLine.arguments[1]), photos = URL(fileURLWithPath: CommandLine.arguments[2])
func load(_ url: URL) -> CGImage? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
func save(_ cg: CGImage, _ name: String) {
    let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
}
func draw(_ w: Int, _ h: Int, _ body: (CGRect) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
    body(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()!
}
func read(_ cg: CGImage, _ label: String, fast: Bool = false, minimum: Float? = nil) {
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = fast ? .fast : .accurate
    r.automaticallyDetectsLanguage = true
    r.usesLanguageCorrection = true
    if let minimum { r.minimumTextHeight = minimum }
    let start = Date()
    do { try VNImageRequestHandler(cgImage: cg).perform([r]) } catch { print("==", label, "FAILED", error); return }
    print("==", label, cg.width, "x", cg.height, String(format: "%.2fs", Date().timeIntervalSince(start)), "lines", r.results?.count ?? 0)
    for o in (r.results ?? []).prefix(60) { let b = o.boundingBox; print(String(format: "   [%.2f %.3f %.2f %.3f] %.1f ", b.minX, 1 - b.maxY, b.width, b.height, o.confidence), o.topCandidates(1).first?.string ?? "") }
}
func scaled(_ cg: CGImage, _ k: CGFloat) -> CGImage {
    let c = CGContext(data: nil, width: Int(CGFloat(cg.width) * k), height: Int(CGFloat(cg.height) * k), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(cg, in: CGRect(x: 0, y: 0, width: c.width, height: c.height)); return c.makeImage()!
}
let font = NSFont.systemFont(ofSize: 26)
let lorem = "The quick brown fox jumps over the lazy dog while the band plays on. Every morning the ferry leaves at seven and comes back with bread. Nobody asked who had painted the boat house green, but everyone liked it. In the evening the lights along the pier come on one by one and the town grows quiet."
let words = [NSAttributedString.Key.font: font]
let columns = draw(1400, 700) { r in
    (lorem as NSString).draw(in: NSRect(x: 60, y: 60, width: 600, height: 580), withAttributes: words)
    ("Second column. " + String(lorem.reversed().prefix(0)) + "Rivers carry more than water. They carry stories, wood, letters and the odd hat. A good map shows where the bends are, and a better one shows why. We walked until the road ended and then we walked some more, end." as NSString).draw(in: NSRect(x: 740, y: 60, width: 600, height: 580), withAttributes: words)
}
save(columns, "columns.png"); read(columns, "columns")
let receipt = draw(700, 900) { r in
    var y: CGFloat = 820
    for (a, b) in [("CORNER CAFE", ""), ("12 Harbor Street", ""), ("", ""), ("2 Flat white", "7.60"), ("1 Croissant", "3.20"), ("1 Orange juice, large", "4.50"), ("Subtotal", "15.30"), ("VAT 10%", "1.53"), ("TOTAL", "16.83"), ("", ""), ("Card ending 0000", "Approved"), ("Thank you!", "")] {
        (a as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 24, weight: .regular)])
        let s = NSAttributedString(string: b, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 24, weight: .regular)]); s.draw(at: NSPoint(x: 660 - s.size().width, y: y)); y -= 56
    }
}
save(receipt, "receipt.png"); read(receipt, "receipt")
let tall = draw(800, 9000) { r in
    for i in 0..<150 { ("Line \(i + 1): message number \(i * 37 % 101) from the long chat" as NSString).draw(at: NSPoint(x: 40, y: 8940 - CGFloat(i) * 59), withAttributes: [.font: NSFont.systemFont(ofSize: 22)]) }
}
save(scaled(tall, 0.2), "tall.png"); read(tall, "tall whole")
for i in 0..<2 { read(tall.cropping(to: CGRect(x: 0, y: i * 1500, width: 800, height: 1600))!, "tall slice \(i)") }
if let faint = load(photos.appendingPathComponent("text-photo.png")) {
    save(faint, "faint.png"); read(faint, "faint")
    for k in [2.0, 3.0, 4.0] { read(scaled(faint, k), "faint x\(k)") }
    let ci = CIImage(cgImage: scaled(faint, 3)); let f = CIFilter.documentEnhancer(); f.inputImage = ci; f.amount = 1
    if let o = f.outputImage, let cg = CIContext().createCGImage(o, from: ci.extent) { save(cg, "faint-enhanced.png"); read(cg, "faint enhanced") }
}
if let page = load(photos.appendingPathComponent("text-page.png")) { save(page, "page.png"); for k in [1.0, 2.0, 3.0] { read(scaled(page, k), "page x\(k)") } }
for file in ((try? FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil)) ?? []) where file.lastPathComponent.hasPrefix("text-receipt") {
    guard let cg = load(file) else { continue }
    save(scaled(cg, min(1, 700 / CGFloat(max(cg.width, cg.height)))), file.deletingPathExtension().lastPathComponent + ".png"); read(cg, file.lastPathComponent)
}
// Do the words of a picture come with codes? Two in one request.
let q = CIFilter.qrCodeGenerator(); q.message = Data("WIFI:S:Harbor Guest;T:WPA;P:seagull-42;;".utf8)
let qr = CIContext().createCGImage(q.outputImage!.transformed(by: .init(scaleX: 9, y: 9)), from: q.outputImage!.transformed(by: .init(scaleX: 9, y: 9)).extent)!
let poster = draw(700, 900) { r in
    NSGraphicsContext.current!.cgContext.interpolationQuality = .none
    NSGraphicsContext.current!.cgContext.draw(qr, in: CGRect(x: 180, y: 300, width: 340, height: 340))
    ("Join our Wi-Fi" as NSString).draw(at: NSPoint(x: 210, y: 720), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
}
save(poster, "poster.png")
let b = VNDetectBarcodesRequest(), t = VNRecognizeTextRequest()
try? VNImageRequestHandler(cgImage: poster).perform([b, t])
print("poster codes", (b.results ?? []).map { ($0.symbology.rawValue, $0.payloadStringValue ?? "nil", $0.boundingBox) }, (t.results ?? []).map { $0.topCandidates(1)[0].string })
// PDF text layer
let data = NSMutableData()
var box = CGRect(x: 0, y: 0, width: 500, height: 300)
let pdf = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
pdf.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
("Hello from a page.\nSecond line here." as NSString).draw(in: CGRect(x: 40, y: 40, width: 400, height: 220), withAttributes: words)
pdf.endPDFPage(); pdf.closePDF()
let doc = PDFDocument(data: data as Data)!, first = doc.page(at: 0)!
print("pdf string", first.string ?? "nil", (first.selection(for: first.bounds(for: .mediaBox))?.selectionsByLine() ?? []).map { ($0.string ?? "", $0.bounds(for: first)) })
