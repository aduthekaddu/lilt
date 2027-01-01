import CoreGraphics
import Foundation
import ImageIO
import LiltCore
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Reads the words, QR codes and barcodes in pictures and PDFs with Vision, on this Mac. The words a PDF already
/// carries are taken as they are, and only the pages without any are looked at.
enum TextReader {
    static func read(_ urls: [URL], control: FileWorkControl) -> FileTransformResult {
        var whole = Sheet(), refusals: [FileTransformRefusal] = []
        for (index, url) in urls.enumerated() {
            let progress = { (share: Double) in control.report((Double(index) + share) / Double(urls.count)) }
            let found = autoreleasepool {
                FileTransformPlan.isPDF(url.lastPathComponent) ? readPDF(url, control, progress) : readPicture(url, control, progress)
            }
            guard !control.isStopped else { return .nothing([]) }
            switch found {
            case .success(var sheet):
                if sheet.text.isEmpty, sheet.codes.isEmpty {
                    // Left out as a whole, and not page by page besides.
                    refusals.append(.noText)
                    sheet.missed = 0
                }
                whole.add(sheet, isFirst: index == 0)
            case .failure(let refusal): refusals.append(refusal)
            }
        }
        let reading = FileReading(text: whole.text, areas: whole.areas, codes: whole.codes, leftOut: refusals.count, pagesLeftOut: whole.missed)
        return reading.isEmpty ? .nothing(refusals) : .read(reading)
    }

    /// What one picture or page holds, or several of them together.
    private struct Sheet {
        var text = ""
        var areas: [PictureArea] = []
        var codes: [ReadCode] = []
        /// Pages that could not be read.
        var missed = 0

        /// Nothing was found, and not every page was read, so nobody can say that there is nothing.
        var isLost: Bool { text.isEmpty && codes.isEmpty && missed > 0 }

        /// The island shows the first page of the first file, so only there it matters where something is.
        mutating func add(_ next: Sheet, isFirst: Bool) {
            if !next.text.isEmpty { text += (text.isEmpty ? "" : "\n\n") + next.text }
            if isFirst { areas = next.areas }
            missed += next.missed
            for var code in next.codes where !codes.contains(where: { $0.payload == code.payload }) {
                if !isFirst { code.area = nil }
                codes.append(code)
            }
        }
    }

    /// A picture as Vision looks at it, given out in rows of pixels.
    private struct Raster {
        let width: Int
        let height: Int
        let rows: (Range<Int>) -> CGImage?
    }

    // MARK: - Pictures

    private static func readPicture(_ url: URL, _ control: FileWorkControl, _ progress: @escaping (Double) -> Void) -> Result<Sheet, FileTransformRefusal> {
        guard UprightPicture.isWhole(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return .failure(.failed) }
        // A fax or a scan can hold a page in each of its pictures. In any other format they are frames or sizes of one.
        let isPages = (CGImageSourceGetType(source) as String?) == UTType.tiff.identifier
        let count = isPages ? max(1, CGImageSourceGetCount(source)) : 1
        var whole = Sheet(), isRead = false
        for index in 0..<count {
            guard !control.isStopped else { return .success(Sheet()) }
            autoreleasepool {
                guard UprightPicture.pixels(of: source, at: index) <= UprightPicture.mostPixels, let picture = UprightPicture.read(source, at: index) else { return whole.missed += 1 }
                let sheet = read(picture, control) { progress((Double(index) + $0) / Double(count)) }
                isRead = true
                whole.add(sheet, isFirst: index == 0)
            }
        }
        return isRead && !whole.isLost ? .success(whole) : .failure(.failed)
    }

    private static func read(_ picture: CGImage, _ control: FileWorkControl, _ progress: @escaping (Double) -> Void) -> Sheet {
        // Vision takes what is transparent for black. The words on it can be black themselves, or white.
        var sheet = Sheet()
        for paper in picture.hasTransparency ? [CGFloat(1), 0] : [1] {
            sheet = look(at: raster(of: picture, on: paper), for: [.words, .codes], control, progress)
            if !sheet.text.isEmpty || !sheet.codes.isEmpty || control.isStopped { break }
        }
        return sheet
    }

    private static func raster(of picture: CGImage, on paper: CGFloat) -> Raster {
        // The letters of a small picture are too few pixels high to be told apart.
        let scale = max(picture.width, picture.height) < 1000 ? 2 : 1
        if scale == 1, !picture.hasTransparency {
            return Raster(width: picture.width, height: picture.height) { picture.cropping(to: CGRect(x: 0, y: $0.lowerBound, width: picture.width, height: $0.count)) }
        }
        let width = picture.width * scale, height = picture.height * scale
        return Raster(width: width, height: height) { rows in
            draw(width: width, rows: rows, of: height, on: paper) { context in
                context.interpolationQuality = .high
                context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
    }

    /// The rows of a sheet `height` pixels high, in colours all displays have. `body` draws the whole sheet.
    private static func draw(width: Int, rows: Range<Int>, of height: Int, on paper: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: rows.count, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: paper, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: rows.count))
        context.translateBy(x: 0, y: CGFloat(rows.upperBound - height))
        body(context)
        return context.makeImage()
    }

    // MARK: - PDFs

    private static let fewestWrittenCharacters = 40
    /// Codes are on tickets, letters and invoices, near the front.
    private static let pagesSearchedForCodes = 10

    private static func readPDF(_ url: URL, _ control: FileWorkControl, _ progress: @escaping (Double) -> Void) -> Result<Sheet, FileTransformRefusal> {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return .failure(.failed) }
        guard !document.isLocked else { return .failure(.needsPassword) }
        guard document.allowsCopying else { return .failure(.notAllowed) }
        var whole = Sheet()
        for index in 0..<document.pageCount {
            guard !control.isStopped else { return .success(Sheet()) }
            autoreleasepool {
                guard let page = document.page(at: index) else { return whole.missed += 1 }
                let written = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // A scan can carry a line of words of the app that made it, and the page itself is still a picture.
                let isWritten = written.count { !$0.isWhitespace } >= fewestWrittenCharacters
                var sheet = Sheet()
                if !isWritten || index < pagesSearchedForCodes {
                    sheet = look(at: raster(of: page), for: isWritten ? [.codes] : [.words, .codes], control) { share in
                        progress((Double(index) + share) / Double(document.pageCount))
                    }
                }
                if isWritten || written.count > sheet.text.count {
                    sheet.text = written
                    sheet.areas = areas(of: page)
                }
                // Its words are there, whatever became of the look for codes.
                if isWritten { sheet.missed = 0 }
                whole.add(sheet, isFirst: index == 0)
            }
            progress(Double(index + 1) / Double(document.pageCount))
        }
        return whole.isLost ? .failure(.failed) : .success(whole)
    }

    private static func raster(of page: PDFPage) -> Raster {
        let box = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        // Letters of a printed page are then as high as Vision reads them best.
        let scale = min(4, 2000 / max(1, size.width))
        // A file can claim any size for its pages.
        func pixels(_ length: CGFloat) -> Int { (length * scale).isFinite ? max(1, Int(min(100_000, length * scale))) : 1 }
        let width = pixels(size.width), height = pixels(size.height)
        return Raster(width: width, height: height) { rows in
            draw(width: width, rows: rows, of: height, on: 1) { context in
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: context)
            }
        }
    }

    /// Where the lines of a page are. A page that lies on its side has none: its places are those before it was turned.
    private static func areas(of page: PDFPage) -> [PictureArea] {
        let box = page.bounds(for: .cropBox)
        guard page.rotation == 0, box.width > 0, box.height > 0 else { return [] }
        return (page.selection(for: box)?.selectionsByLine() ?? []).prefix(FileReading.mostAreas).map {
            let line = $0.bounds(for: page)
            return PictureArea(x: (line.minX - box.minX) / box.width, y: (box.maxY - line.maxY) / box.height, width: line.width / box.width,
                               height: line.height / box.height)
        }
    }

    // MARK: - Vision

    private struct Wanted: OptionSet {
        let rawValue: Int
        static let words = Wanted(rawValue: 1), codes = Wanted(rawValue: 2)
    }

    /// Vision's own doubt. Below this it takes the grain of paper for letters.
    private static let leastConfidence: Float = 0.4

    private static func look(at raster: Raster, for wanted: Wanted, _ control: FileWorkControl, _ progress: @escaping (Double) -> Void) -> Sheet {
        let cuts = PictureSlices(width: raster.width, height: raster.height)
        var lines: [ReadLine] = [], codes: [ReadCode] = [], isWhole = true
        for index in cuts.slices.indices {
            autoreleasepool {
                guard !control.isStopped else { return }
                guard let slice = raster.rows(cuts.slices[index]) else { return isWhole = false }
                let words = VNRecognizeTextRequest(), barcodes = VNDetectBarcodesRequest()
                words.recognitionLevel = .accurate
                words.usesLanguageCorrection = true
                words.automaticallyDetectsLanguage = true
                words.progressHandler = { _, share, _ in progress((Double(index) + share) / Double(cuts.slices.count)) }
                var requests: [VNRequest] = []
                if wanted.contains(.codes) { requests.append(barcodes) }
                if wanted.contains(.words) { requests.append(words) }
                control.step(cancel: { [requests] in requests.forEach { $0.cancel() } }) {
                    do { try VNImageRequestHandler(cgImage: slice).perform(requests) } catch { if !control.isStopped { isWhole = false } }
                }

                for line in words.results ?? [] {
                    guard let best = line.topCandidates(1).first, best.confidence >= leastConfidence,
                          let area = cuts.area(PictureArea(line.boundingBox), in: index) else { continue }
                    lines.append(ReadLine(text: best.string, area: area))
                }
                for code in barcodes.results ?? [] {
                    guard let payload = code.payloadStringValue, !payload.isEmpty, !codes.contains(where: { $0.payload == payload }) else { continue }
                    codes.append(ReadCode(payload: payload, isQR: [.qr, .microQR].contains(code.symbology), area: cuts.whole(PictureArea(code.boundingBox), in: index)))
                }
            }
        }
        return Sheet(text: ReadLine.text(of: lines), areas: lines.map(\.area), codes: codes, missed: isWhole ? 0 : 1)
    }
}

private extension PictureArea {
    /// Vision counts from the bottom.
    init(_ box: CGRect) {
        self.init(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}
