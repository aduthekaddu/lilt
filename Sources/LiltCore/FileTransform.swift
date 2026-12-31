import Foundation

/// Built-in local file transforms available from the Floating Tray and Shelf context menu.
public enum FileTransformKind: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case optimizeImage
    case convertToJPEG
    case convertToPNG
    case stripMetadata
    case mergePDF
    case compress
    case extractArchive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .optimizeImage: "Optimize Image"
        case .convertToJPEG: "Convert to JPEG"
        case .convertToPNG: "Convert to PNG"
        case .stripMetadata: "Strip EXIF Metadata"
        case .mergePDF: "Combine to PDF"
        case .compress: "Compress to Zip"
        case .extractArchive: "Extract Archive"
        }
    }

    public var symbol: String {
        switch self {
        case .optimizeImage: "wand.and.stars"
        case .convertToJPEG: "photo"
        case .convertToPNG: "photo.on.rectangle"
        case .stripMetadata: "eye.slash"
        case .mergePDF: "doc.richtext"
        case .compress: "doc.zipper"
        case .extractArchive: "archivebox"
        }
    }
}

/// Pure file-extension classification, available action selection, output naming, and savings math.
public enum FileTransformPlan {
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "bmp", "gif",
    ]
    public static let pdfExtensions: Set<String> = ["pdf"]
    public static let zipExtensions: Set<String> = ["zip"]

    public static func fileExtension(of name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext
    }

    public static func stem(of name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }

    public static func isImage(_ name: String) -> Bool {
        imageExtensions.contains(fileExtension(of: name))
    }

    public static func isPDF(_ name: String) -> Bool {
        pdfExtensions.contains(fileExtension(of: name))
    }

    public static func isZip(_ name: String) -> Bool {
        zipExtensions.contains(fileExtension(of: name))
    }

    /// Which transforms apply to this set of file names (in shelf or tray order).
    public static func availableTransforms(for names: [String]) -> [FileTransformKind] {
        guard !names.isEmpty else { return [] }
        if names.count == 1, isZip(names[0]) {
            return [.extractArchive]
        }
        let allImages = names.allSatisfy(isImage)
        if allImages {
            let hasNonGIF = names.contains { fileExtension(of: $0) != "gif" }
            if hasNonGIF {
                return [.optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata, .mergePDF, .compress]
            }
            return [.convertToJPEG, .convertToPNG, .mergePDF, .compress]
        }
        let allPDFOrImage = names.allSatisfy { isPDF($0) || isImage($0) }
        if allPDFOrImage && names.count >= 2 {
            return [.mergePDF, .compress]
        }
        return [.compress]
    }

    /// Whether a single `.zip` dropped on the Zip / Unzip tile should extract instead of re-zipping.
    public static func shouldExtractArchive(for names: [String]) -> Bool {
        names.count == 1 && isZip(names[0])
    }

    /// Output file or folder name before non-clobbering numbering (`FileNaming.numbered`).
    public static func outputFilename(for kind: FileTransformKind, inputs: [String], prefersPNGForOptimize: Bool = false) -> String {
        let first = inputs.first ?? "File"
        let base = stem(of: first)
        switch kind {
        case .optimizeImage:
            let ext = prefersPNGForOptimize ? "png" : "jpg"
            return "\(base)-optimized.\(ext)"
        case .convertToJPEG:
            return "\(base).jpg"
        case .convertToPNG:
            return "\(base).png"
        case .stripMetadata:
            let originalExt = fileExtension(of: first)
            let ext = (originalExt == "jpg" || originalExt == "jpeg") ? "jpg" : "png"
            return "\(base)-clean.\(ext)"
        case .mergePDF:
            return inputs.count == 1 ? "\(base).pdf" : "Merged.pdf"
        case .compress:
            return inputs.count == 1 ? "\(base).zip" : "Archive.zip"
        case .extractArchive:
            return base
        }
    }

    /// Short tile badge describing size savings after an image optimize or compression pass.
    public static func savingsSummary(originalBytes: Int64, outputBytes: Int64) -> String {
        guard originalBytes > 0, outputBytes > 0 else { return "Done" }
        if outputBytes < originalBytes {
            let pct = Int(((Double(originalBytes - outputBytes) / Double(originalBytes)) * 100).rounded())
            if pct >= 1 { return "Saved \(pct)%" }
        }
        return "Optimized"
    }
}
