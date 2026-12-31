import AppKit
import Foundation
import ImageIO
import LiltCore
import PDFKit
import UniformTypeIdentifiers

/// Outcome of a local file transform run from the Floating Tray or Shelf.
struct FileTransformResult: Equatable, Sendable {
    let outputs: [URL]
    let summary: String
}

/// Native macOS local file transform engine using ImageIO, PDFKit, and ditto.
///
/// Runs off the main thread in a private 0700 staging folder and publishes outputs beside the
/// source files without overwriting existing files.
enum FileTransformer {
    static func run(_ kind: FileTransformKind, on urls: [URL]) async -> FileTransformResult? {
        guard !urls.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(kind, on: urls))
            }
        }
    }

    private static func runSync(_ kind: FileTransformKind, on urls: [URL]) -> FileTransformResult? {
        switch kind {
        case .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata:
            return transformImages(kind, urls: urls)
        case .mergePDF:
            return mergeToPDF(urls)
        case .compress:
            guard let archive = FileCompressor.zipReturningURL(urls) else { return nil }
            let original = urls.reduce(Int64(0)) { $0 + fileSize($1) }
            let compressed = fileSize(archive)
            let summary = FileTransformPlan.savingsSummary(originalBytes: original, outputBytes: compressed)
            return FileTransformResult(outputs: [archive], summary: summary == "Optimized" ? "Zipped" : summary)
        case .extractArchive:
            return extractArchive(urls)
        }
    }

    // MARK: - ImageIO Transforms

    private static func transformImages(_ kind: FileTransformKind, urls: [URL]) -> FileTransformResult? {
        let imageURLs = urls.filter { FileTransformPlan.isImage($0.lastPathComponent) }
        guard !imageURLs.isEmpty else { return nil }

        var outputs: [URL] = []
        var skippedAnimated = 0
        var totalOriginal: Int64 = 0
        var totalOutput: Int64 = 0

        for url in imageURLs {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            // Never silently flatten animated multi-frame images (such as animated GIFs) when optimizing or cleaning.
            if (kind == .optimizeImage || kind == .stripMetadata), CGImageSourceGetCount(source) > 1 {
                skippedAnimated += 1
                continue
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = props?[kCGImagePropertyOrientation]

            let alphaInfo = cgImage.alphaInfo
            let hasAlpha = alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast
            let folder = url.deletingLastPathComponent()
            guard let work = FileCompressor.privateDirectory(near: folder) else { continue }
            defer { try? FileManager.default.removeItem(at: work) }

            let targetType: UTType
            let quality: Double?
            let outputName: String
            switch kind {
            case .optimizeImage:
                let usePNG = hasAlpha
                targetType = usePNG ? .png : .jpeg
                quality = usePNG ? nil : 0.80
                outputName = FileTransformPlan.outputFilename(for: .optimizeImage, inputs: [url.lastPathComponent], prefersPNGForOptimize: usePNG)
            case .convertToJPEG:
                targetType = .jpeg
                quality = 0.88
                outputName = FileTransformPlan.outputFilename(for: .convertToJPEG, inputs: [url.lastPathComponent])
            case .convertToPNG:
                targetType = .png
                quality = nil
                outputName = FileTransformPlan.outputFilename(for: .convertToPNG, inputs: [url.lastPathComponent])
            case .stripMetadata:
                let ext = FileTransformPlan.fileExtension(of: url.lastPathComponent)
                let useJPEG = ext == "jpg" || ext == "jpeg"
                targetType = useJPEG ? .jpeg : .png
                quality = useJPEG ? 0.90 : nil
                outputName = FileTransformPlan.outputFilename(for: .stripMetadata, inputs: [url.lastPathComponent])
            default:
                continue
            }

            let staged = work.appendingPathComponent("output.\(targetType.preferredFilenameExtension ?? "png")")
            guard let destination = CGImageDestinationCreateWithURL(staged as CFURL, targetType.identifier as CFString, 1, nil) else {
                continue
            }

            // Writing from CGImage strips EXIF, GPS, TIFF, and IPTC metadata while preserving orientation.
            var options: [CFString: Any] = [:]
            if let quality {
                options[kCGImageDestinationLossyCompressionQuality] = quality
            }
            if let orientation {
                options[kCGImagePropertyOrientation] = orientation
            }
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { continue }

            guard let published = FileCompressor.placeURL(staged, in: folder, as: outputName) else { continue }
            totalOriginal += fileSize(url)
            totalOutput += fileSize(published)
            outputs.append(published)
        }

        guard !outputs.isEmpty else { return nil }
        let summary: String
        switch kind {
        case .optimizeImage:
            if skippedAnimated > 0 {
                summary = "\(outputs.count) saved, \(skippedAnimated) skipped"
            } else {
                summary = FileTransformPlan.savingsSummary(originalBytes: totalOriginal, outputBytes: totalOutput)
            }
        case .convertToJPEG:
            summary = outputs.count == 1 ? "Saved JPEG" : "\(outputs.count) JPEGs"
        case .convertToPNG:
            summary = outputs.count == 1 ? "Saved PNG" : "\(outputs.count) PNGs"
        case .stripMetadata:
            summary = skippedAnimated > 0 ? "\(outputs.count) clean, \(skippedAnimated) skipped" : "Cleaned EXIF"
        default:
            summary = "Done"
        }
        return FileTransformResult(outputs: outputs, summary: summary)
    }

    // MARK: - PDF Merge & Image-to-PDF

    private static func mergeToPDF(_ urls: [URL]) -> FileTransformResult? {
        guard let first = urls.first else { return nil }
        let folder = first.deletingLastPathComponent()
        guard let work = FileCompressor.privateDirectory(near: folder) else { return nil }
        defer { try? FileManager.default.removeItem(at: work) }

        let merged = PDFDocument()
        for url in urls {
            let name = url.lastPathComponent
            if FileTransformPlan.isPDF(name), let doc = PDFDocument(url: url) {
                for index in 0..<doc.pageCount {
                    if let page = doc.page(at: index) {
                        merged.insert(page, at: merged.pageCount)
                    }
                }
            } else if FileTransformPlan.isImage(name), let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                merged.insert(page, at: merged.pageCount)
            }
        }
        guard merged.pageCount > 0 else { return nil }

        let staged = work.appendingPathComponent("merged.pdf")
        guard merged.write(to: staged) else { return nil }
        let outputName = FileTransformPlan.outputFilename(for: .mergePDF, inputs: urls.map(\.lastPathComponent))
        guard let published = FileCompressor.placeURL(staged, in: folder, as: outputName) else { return nil }
        let pages = merged.pageCount
        let summary = pages == 1 ? "1 page PDF" : "\(pages) pages"
        return FileTransformResult(outputs: [published], summary: summary)
    }

    // MARK: - Archive Extraction

    private static func extractArchive(_ urls: [URL]) -> FileTransformResult? {
        guard let archive = urls.first, FileTransformPlan.isZip(archive.lastPathComponent) else { return nil }
        let fileManager = FileManager.default
        let folder = archive.deletingLastPathComponent()
        guard let work = FileCompressor.privateDirectory(near: folder) else { return nil }
        defer { try? fileManager.removeItem(at: work) }

        let extractDir = work.appendingPathComponent("extracted", isDirectory: true)
        do {
            try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: false)
        } catch {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: FileCompressor.ditto)
        process.arguments = ["-x", "-k", archive.path, extractDir.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        // Keep hidden payload files (such as .env or .gitignore); filter only macOS archive metadata.
        let entries = ((try? fileManager.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }
        guard !entries.isEmpty else { return nil }

        let sourceToPublish: URL
        let targetName: String
        if entries.count == 1 {
            sourceToPublish = entries[0]
            targetName = entries[0].lastPathComponent
        } else {
            sourceToPublish = extractDir
            targetName = FileTransformPlan.outputFilename(for: .extractArchive, inputs: [archive.lastPathComponent])
        }

        guard let published = FileCompressor.placeURL(sourceToPublish, in: folder, as: targetName) else { return nil }
        return FileTransformResult(outputs: [published], summary: "Extracted")
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
