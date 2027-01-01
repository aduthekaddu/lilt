import AppKit
import Foundation
import ImageIO
import LiltCore
import PDFKit
import UniformTypeIdentifiers

/// Outcome of a local file transform run from the Floating Tray or Shelf.
enum FileTransformResult: Equatable, Sendable {
    case made([URL], summary: String)
    /// The words and codes in the files. Nothing was written.
    case read(FileReading)
    /// Nothing was written, for one reason per file that was left out. None when the work was stopped.
    case nothing([FileTransformRefusal])
}

extension FileTransformRefusal: Error {}

/// Native macOS local file transform engine using ImageIO, Vision, PDFKit, and ditto.
///
/// Runs off the main thread in a private 0700 staging folder and publishes outputs beside the
/// source files without overwriting existing files. The files it reads are never written to.
enum FileTransformer {
    /// `fallback` takes what has no place beside its original: in a folder that cannot be written in, such as that of
    /// a locked card, or that went away meanwhile. What is on the shelf from there is there until it is taken off.
    static func run(_ kind: FileTransformKind, on urls: [URL], control: FileWorkControl = FileWorkControl(),
                    fallback: URL = ClipboardShelf.cacheDirectory) async -> FileTransformResult {
        guard !urls.isEmpty else { return .nothing([]) }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Job(control: control, fallback: fallback).run(kind, on: urls)
                continuation.resume(returning: result)
            }
        }
    }
}

private struct Job {
    let control: FileWorkControl
    let fallback: URL

    func run(_ kind: FileTransformKind, on urls: [URL]) -> FileTransformResult {
        let result: FileTransformResult = switch kind {
        case .copyText: TextReader.read(urls, control: control)
        case .removeBackground, .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata: transformImages(kind, urls: urls)
        case .mergePDF: mergeToPDF(urls)
        case .compress: compress(urls)
        case .extractArchive: extractArchive(urls)
        }
        guard case .made(let outputs, let summary) = result,
              outputs.contains(where: { $0.deletingLastPathComponent().path == fallback.path }),
              !urls.contains(where: { $0.deletingLastPathComponent().path == fallback.path }) else { return result }
        return .made(outputs, summary: "\(summary), only on the shelf")
    }

    private func place(_ staged: URL, beside folder: URL, as name: String) -> URL? {
        FileCompressor.placeURL(staged, in: folder, as: name, or: fallback)
    }

    /// Why a file could not be written.
    private func reason(in folder: URL, bytes: Int64) -> FileTransformRefusal { FileCompressor.isFull(folder, for: bytes) ? .noSpace : .failed }

    // MARK: - Pictures

    /// A finished picture that has no place yet.
    private struct Staged {
        let file: URL
        let folder: URL
        let name: String
        let originalBytes: Int64
    }

    /// Every picture is finished before the first gets its place, so stopping halfway leaves none.
    private func transformImages(_ kind: FileTransformKind, urls: [URL]) -> FileTransformResult {
        let pictures = urls.filter { FileTransformPlan.isImage($0.lastPathComponent) }
        var staged: [Staged] = [], refusals = Array(repeating: FileTransformRefusal.failed, count: urls.count - pictures.count)
        var staging: [URL: URL] = [:]
        defer { staging.values.forEach(StagingFolders.shared.remove) }

        for (index, url) in pictures.enumerated() {
            guard !control.isStopped else { return .nothing([]) }
            let folder = url.deletingLastPathComponent()
            guard let work = staging[folder] ?? FileCompressor.privateDirectory(near: folder) else {
                refusals.append(reason(in: folder, bytes: 0))
                continue
            }
            staging[folder] = work
            switch autoreleasepool(invoking: { stage(kind, url, as: work.appendingPathComponent("\(index)")) }) {
            case .success(let picture): staged.append(picture)
            // The rest would only fail for the same reason, one after the other.
            case .failure(.noSpace): return .nothing([.noSpace])
            case .failure(let refusal): refusals.append(refusal)
            }
            // One picture alone says no more than that it is being worked on.
            if pictures.count > 1 { control.report(Double(index + 1) / Double(pictures.count)) }
        }
        guard !control.isStopped else { return .nothing([]) }

        var outputs: [URL] = [], originalBytes: Int64 = 0
        for picture in staged {
            // Between two disks each of them is copied, which can take its time.
            guard !control.isStopped else {
                outputs.forEach { try? FileManager.default.removeItem(at: $0) }
                return .nothing([])
            }
            guard let url = place(picture.file, beside: picture.folder, as: picture.name) else {
                refusals.append(.failed)
                continue
            }
            outputs.append(url)
            originalBytes += picture.originalBytes
        }
        guard !outputs.isEmpty else { return .nothing(refusals) }
        let bytes = outputs.reduce(Int64(0)) { $0 + fileSize($1) }
        let summary = switch kind {
        case .removeBackground: outputs.count == 1 ? bytes.formatted(.byteCount(style: .file)) : "\(outputs.count) cutouts"
        case .optimizeImage: FileTransformPlan.savingsSummary(originalBytes: originalBytes, outputBytes: bytes)
        case .convertToJPEG: outputs.count == 1 ? "Saved JPEG" : "\(outputs.count) JPEGs"
        case .convertToPNG: outputs.count == 1 ? "Saved PNG" : "\(outputs.count) PNGs"
        case .stripMetadata: "Cleaned EXIF"
        case .copyText, .mergePDF, .compress, .extractArchive: "Done"
        }
        return .made(outputs, summary: FileTransformPlan.summary(summary, leaving: refusals))
    }

    private func stage(_ kind: FileTransformKind, _ url: URL, as file: URL) -> Result<Staged, FileTransformRefusal> {
        guard UprightPicture.isWhole(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              UprightPicture.pixels(of: source) <= UprightPicture.mostPixels else { return .failure(.failed) }
        // Never silently flatten animated multi-frame images (such as animated GIFs) when optimizing or cleaning.
        if FileTransformPlan.keepsEveryFrame(kind), CGImageSourceGetCount(source) > 1 { return .failure(.animated) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]

        // Writing from CGImage strips EXIF, GPS, TIFF, and IPTC metadata while preserving orientation.
        var options: [CFString: Any] = [:]
        let picture: CGImage
        if kind == .removeBackground {
            guard let upright = UprightPicture.read(source) else { return .failure(.failed) }
            switch PictureCutout.cut(upright, control: control) {
            case .success(let cutout): picture = cutout
            case .failure(let refusal): return .failure(refusal)
            }
            // As large on a page as the original.
            for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { options[key] = properties?[key] }
        } else {
            guard let read = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .failure(.failed) }
            picture = read
            options[kCGImagePropertyOrientation] = properties?[kCGImagePropertyOrientation]
        }

        let name = url.lastPathComponent
        let type: UTType
        switch kind {
        case .optimizeImage: type = picture.hasTransparency ? .png : .jpeg
        case .convertToJPEG: type = .jpeg
        case .stripMetadata: type = ["jpg", "jpeg"].contains(FileTransformPlan.fileExtension(of: name)) ? .jpeg : .png
        default: type = .png
        }
        if type == .jpeg {
            let quality: Double = switch kind {
            case .optimizeImage: 0.80
            case .convertToJPEG: 0.88
            default: 0.90
            }
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        let bytes = fileSize(url)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil) else {
            return .failure(reason(in: file.deletingLastPathComponent(), bytes: bytes))
        }
        CGImageDestinationAddImage(destination, picture, options as CFDictionary)
        // Read back too: on a disk that filled up meanwhile a file can be there and end early.
        guard CGImageDestinationFinalize(destination), UprightPicture.isWhole(file) else {
            return .failure(reason(in: file.deletingLastPathComponent(), bytes: bytes))
        }
        return .success(Staged(file: file, folder: url.deletingLastPathComponent(),
                               name: FileTransformPlan.outputFilename(for: kind, inputs: [name], prefersPNGForOptimize: type == .png), originalBytes: bytes))
    }

    // MARK: - PDF Merge & Image-to-PDF

    private func mergeToPDF(_ urls: [URL]) -> FileTransformResult {
        let folder = urls[0].deletingLastPathComponent()
        guard let work = FileCompressor.privateDirectory(near: folder) else { return .nothing([reason(in: folder, bytes: 0)]) }
        defer { StagingFolders.shared.remove(work) }

        let merged = PDFDocument()
        var refusals: [FileTransformRefusal] = []
        for (index, url) in urls.enumerated() {
            guard !control.isStopped else { return .nothing([]) }
            let name = url.lastPathComponent, before = merged.pageCount
            if FileTransformPlan.isPDF(name), let document = PDFDocument(url: url) {
                if document.isLocked {
                    refusals.append(.needsPassword)
                    continue
                }
                for index in 0..<document.pageCount {
                    if let page = document.page(at: index) { merged.insert(page, at: merged.pageCount) }
                }
            } else if FileTransformPlan.isImage(name), UprightPicture.isWhole(url), let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                merged.insert(page, at: merged.pageCount)
            }
            if merged.pageCount == before { refusals.append(.failed) }
            if urls.count > 1 { control.report(0.9 * Double(index + 1) / Double(urls.count)) }
        }
        let pages = merged.pageCount
        guard pages > 0 else { return .nothing(refusals) }

        let staged = work.appendingPathComponent("merged.pdf")
        guard merged.write(to: staged), isWhole(staged, pages: pages) else { return .nothing([reason(in: work, bytes: urls.reduce(0) { $0 + fileSize($1) })]) }
        guard !control.isStopped else { return .nothing([]) }
        let outputName = FileTransformPlan.outputFilename(for: .mergePDF, inputs: urls.map(\.lastPathComponent))
        guard let published = place(staged, beside: folder, as: outputName) else { return .nothing([reason(in: folder, bytes: 0)]) }
        return .made([published], summary: FileTransformPlan.summary(pages == 1 ? "1 page PDF" : "\(pages) pages", leaving: refusals))
    }

    /// PDFKit does not say so when the disk filled up while it wrote. The end of a PDF is written last.
    private func isWhole(_ file: URL, pages: Int) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), PDFDocument(data: data)?.pageCount == pages else { return false }
        return data.suffix(1024).range(of: Data("%%EOF".utf8)) != nil
    }

    // MARK: - Archives

    private func compress(_ urls: [URL]) -> FileTransformResult {
        guard let archive = FileCompressor.zipReturningURL(urls, control: control, or: fallback) else {
            let folder = urls[0].deletingLastPathComponent()
            return .nothing(control.isStopped ? [] : [reason(in: folder, bytes: urls.reduce(0) { $0 + fileSize($1) } / 2)])
        }
        let original = urls.reduce(Int64(0)) { $0 + fileSize($1) }
        let summary = FileTransformPlan.savingsSummary(originalBytes: original, outputBytes: fileSize(archive))
        return .made([archive], summary: summary == "Optimized" ? "Zipped" : summary)
    }

    private func extractArchive(_ urls: [URL]) -> FileTransformResult {
        let archive = urls[0]
        guard FileTransformPlan.isZip(archive.lastPathComponent) else { return .nothing([.failed]) }
        let fileManager = FileManager.default
        let folder = archive.deletingLastPathComponent()
        guard let work = FileCompressor.privateDirectory(near: folder) else { return .nothing([reason(in: folder, bytes: 0)]) }
        defer { StagingFolders.shared.remove(work) }

        let extractDir = work.appendingPathComponent("extracted", isDirectory: true)
        guard (try? fileManager.createDirectory(at: extractDir, withIntermediateDirectories: false)) != nil,
              FileCompressor.runDitto(["-x", "-k", archive.path, extractDir.path], control: control) else {
            return .nothing(control.isStopped ? [] : [reason(in: work, bytes: 0)])
        }

        // Keep hidden payload files (such as .env or .gitignore); filter only macOS archive metadata.
        let entries = ((try? fileManager.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }
        guard !entries.isEmpty else { return .nothing([.failed]) }

        let sourceToPublish: URL
        let targetName: String
        if entries.count == 1 {
            sourceToPublish = entries[0]
            targetName = entries[0].lastPathComponent
        } else {
            sourceToPublish = extractDir
            targetName = FileTransformPlan.outputFilename(for: .extractArchive, inputs: [archive.lastPathComponent])
        }

        guard let published = place(sourceToPublish, beside: folder, as: targetName) else { return .nothing([reason(in: folder, bytes: 0)]) }
        return .made([published], summary: "Extracted")
    }

    private func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}

/// Reads pictures the way they are looked at.
enum UprightPicture {
    /// More than any camera or scanner takes at once. A file of a few bytes can claim any size, and all of it would have
    /// to be in memory.
    static let mostPixels = 200_000_000

    static func pixels(of source: CGImageSource, at index: Int = 0) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let (pixels, isTooMany) = width.multipliedReportingOverflow(by: height)
        return isTooMany ? .max : pixels
    }

    /// A picture of a file in full size and turned upright, or nil when there is none.
    static func read(_ source: CGImageSource, at index: Int = 0) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        // As it is in the file, with all its colours, unless it has to be turned.
        guard let turn = properties?[kCGImagePropertyOrientation] as? Int, turn != 1,
              let width = properties?[kCGImagePropertyPixelWidth] as? Int, let height = properties?[kCGImagePropertyPixelHeight] as? Int else {
            return CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        return read(source, at: index, side: max(width, height))
    }

    /// At most `side` pixels wide and high. A picture is not made larger.
    static func read(_ source: CGImageSource, at index: Int = 0, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    /// Not one that is still being downloaded, or that found no room on a disk.
    static func isWhole(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        return !PictureFile.isCutShort(size: Int(size)) { place, count in
            guard (try? handle.seek(toOffset: UInt64(place))) != nil else { return [] }
            return [UInt8]((try? handle.read(upToCount: count)) ?? Data())
        }
    }
}

extension CGImage {
    var hasTransparency: Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) }
}
