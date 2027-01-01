import Foundation

/// Built-in local file transforms available from the Floating Tray and Shelf context menu.
public enum FileTransformKind: String, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case removeBackground
    case copyText
    case optimizeImage
    case convertToJPEG
    case convertToPNG
    case stripMetadata
    case mergePDF
    case makeSmaller
    case fit25MB
    case fit8MB
    case makeGIF
    case saveSound
    case splitPDF
    case compress
    case extractArchive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .removeBackground: "Remove Background"
        case .copyText: "Copy Text or Code"
        case .optimizeImage: "Optimize Image"
        case .convertToJPEG: "Convert to JPEG"
        case .convertToPNG: "Convert to PNG"
        case .stripMetadata: "Strip EXIF Metadata"
        case .mergePDF: "Combine to PDF"
        case .makeSmaller: "Make Smaller"
        case .fit25MB: "Fit in 25 MB"
        case .fit8MB: "Fit in 8 MB"
        case .makeGIF: "Make a GIF"
        case .saveSound: "Save the Sound"
        case .splitPDF: "Split into Pages"
        case .compress: "Compress to Zip"
        case .extractArchive: "Extract Archive"
        }
    }

    public var symbol: String {
        switch self {
        case .removeBackground: "scissors"
        case .copyText: "text.viewfinder"
        case .optimizeImage: "wand.and.stars"
        case .convertToJPEG: "photo"
        case .convertToPNG: "photo.on.rectangle"
        case .stripMetadata: "eye.slash"
        case .mergePDF: "doc.richtext"
        case .makeSmaller: "arrow.down.right.and.arrow.up.left"
        case .fit25MB: "25.circle"
        case .fit8MB: "8.circle"
        case .makeGIF: "film.stack"
        case .saveSound: "waveform"
        case .splitPDF: "rectangle.split.1x2"
        case .compress: "doc.zipper"
        case .extractArchive: "archivebox"
        }
    }

    /// Its name where there is room for one or two short words: a tile of the tray, the open island's header.
    public var shortTitle: String {
        switch self {
        case .removeBackground: "Cut Out"
        case .copyText: "Copy Text"
        case .optimizeImage: "Optimize"
        case .convertToJPEG: "To JPEG"
        case .convertToPNG: "To PNG"
        case .stripMetadata: "Clean"
        case .mergePDF: "To PDF"
        case .makeSmaller: "Smaller"
        case .fit25MB: "25 MB"
        case .fit8MB: "8 MB"
        case .makeGIF: "GIF"
        case .saveSound: "Sound"
        case .splitPDF: "Split"
        case .compress: "Zip"
        case .extractArchive: "Unzip"
        }
    }

    /// What the island says while it runs.
    public var doing: String {
        switch self {
        case .removeBackground: "Removing the background"
        case .copyText: "Reading the text"
        case .optimizeImage: "Optimizing"
        case .convertToJPEG: "Converting to JPEG"
        case .convertToPNG: "Converting to PNG"
        case .stripMetadata: "Removing the metadata"
        case .mergePDF: "Making a PDF"
        case .makeSmaller: "Making it smaller"
        case .fit25MB: "Fitting it in 25 MB"
        case .fit8MB: "Fitting it in 8 MB"
        case .makeGIF: "Making a GIF"
        case .saveSound: "Saving the sound"
        case .splitPDF: "Splitting the pages"
        case .compress: "Zipping"
        case .extractArchive: "Unzipping"
        }
    }

    /// What the island says once it is done.
    public var done: String {
        switch self {
        case .removeBackground: "Background removed"
        case .copyText: "Text copied"
        case .optimizeImage: "Optimized"
        case .convertToJPEG, .convertToPNG: "Converted"
        case .stripMetadata: "Metadata removed"
        case .mergePDF: "PDF made"
        case .makeSmaller: "Made smaller"
        case .fit25MB: "Fits in 25 MB"
        case .fit8MB: "Fits in 8 MB"
        case .makeGIF: "GIF made"
        case .saveSound: "Sound saved"
        case .splitPDF: "Split into pages"
        case .compress: "Zipped"
        case .extractArchive: "Unzipped"
        }
    }

    /// What to say when it stands still because macOS gets something ready that it needs. macOS does that once for
    /// each app, and for the text reader it took 25 seconds.
    var preparation: String? { self == .copyText ? "macOS prepares its text reader the first time." : nil }

    /// Whether the files in another order give another result.
    var isOrdered: Bool { self == .mergePDF || self == .copyText }

    /// Whether its result is something to look at, so the island shows it from the start. The others put a file on the
    /// shelf, and the island shows them only when they take long or go wrong.
    public var hasPage: Bool {
        switch self {
        case .removeBackground, .copyText, .makeSmaller, .fit25MB, .fit8MB, .makeGIF: true
        case .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata, .mergePDF, .saveSound, .splitPDF, .compress, .extractArchive: false
        }
    }

    /// Whether it keeps the Mac's one video encoder busy for a while. These go one after the other.
    public var isHeavy: Bool {
        switch self {
        case .makeSmaller, .fit25MB, .fit8MB, .makeGIF, .saveSound: true
        case .removeBackground, .copyText, .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata, .mergePDF, .splitPDF, .compress, .extractArchive: false
        }
    }

    /// Whether it is there to save space, so that the island shows how much.
    public var shrinks: Bool { [.makeSmaller, .fit25MB, .fit8MB].contains(self) }

    /// The bytes that what it makes has to fit in: what Discord and what most mail takes.
    public var limit: Int64? {
        switch self {
        case .fit25MB: 25_000_000
        case .fit8MB: 8_000_000
        default: nil
        }
    }
}

/// Why a transform made nothing of a file.
public enum FileTransformRefusal: Equatable, Hashable, Sendable {
    /// It moves, and only its first frame would be left.
    case animated
    /// Nothing in the picture stands out from the rest.
    case noSubject
    case noText
    case needsPassword
    /// It opens, but its owner does not let this be done with it.
    case notAllowed
    /// Any smaller, and it would show or be heard.
    case small
    /// No picture would be left of so long a video in so few bytes.
    case tooLong
    case noSound
    case onePage
    case noSpace
    /// It cannot be read, or the result has no place.
    case failed
}

/// Pure file-extension classification, available action selection, output naming, and savings math.
public enum FileTransformPlan {
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "bmp", "gif",
    ]
    public static let pdfExtensions: Set<String> = ["pdf"]
    public static let zipExtensions: Set<String> = ["zip"]
    /// What the Mac plays by itself.
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    public static let soundExtensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac", "flac"]

    public static func fileExtension(of name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext
    }

    public static func stem(of name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }

    /// The start of a name for something new, with room for what comes after it. A disk takes 255 bytes for the whole.
    private static func shortStem(of name: String) -> String {
        var base = stem(of: name)
        while base.utf8.count > 220 { base.removeLast() }
        return base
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

    public static func isVideo(_ name: String) -> Bool { videoExtensions.contains(fileExtension(of: name)) }
    public static func isSound(_ name: String) -> Bool { soundExtensions.contains(fileExtension(of: name)) }

    /// Which transforms apply to this set of file names (in shelf or tray order).
    public static func availableTransforms(for names: [String]) -> [FileTransformKind] {
        guard !names.isEmpty else { return [] }
        if names.count == 1, isZip(names[0]) {
            return [.extractArchive]
        }
        let allImages = names.allSatisfy(isImage)
        if allImages {
            // A name does not tell whether a GIF moves. One that does is left as it is, and the island says why (`refusal`).
            return [.removeBackground, .copyText, .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata, .mergePDF, .compress]
        }
        let allPDFOrImage = names.allSatisfy { isPDF($0) || isImage($0) }
        if allPDFOrImage {
            return names.count >= 2 ? [.copyText, .mergePDF, .compress] : [.copyText, .splitPDF, .compress]
        }
        if names.allSatisfy(isVideo) { return [.makeSmaller, .makeGIF, .fit25MB, .fit8MB, .saveSound, .compress] }
        if names.allSatisfy({ isVideo($0) || isSound($0) }) { return [.makeSmaller, .compress] }
        return [.compress]
    }

    /// Those of them that stand in the right-click menu itself. The rest are one step further, in Transform.
    public static func leadingTransforms(for names: [String]) -> [FileTransformKind] {
        availableTransforms(for: names).filter { [.removeBackground, .copyText, .makeSmaller, .makeGIF].contains($0) }
    }

    /// What the tray offers for the files being dragged, between Keep and AirDrop. `names` is empty when they are not
    /// known yet, and the tray then offers what fits most files.
    public static func trayTransforms(for names: [String]) -> [FileTransformKind] {
        guard !names.isEmpty else { return [.optimizeImage, .mergePDF, .compress] }
        // Two formats and the metadata are left to the menu, so that a tray of pictures has two rows as well. A video
        // hardly gets smaller in a zip.
        let left: [FileTransformKind] = [.convertToJPEG, .convertToPNG, .stripMetadata] + (names.allSatisfy(isVideo) ? [.compress] : [])
        return availableTransforms(for: names).filter { !left.contains($0) }
    }

    /// Whether a single `.zip` dropped on the Zip / Unzip tile should extract instead of re-zipping.
    public static func shouldExtractArchive(for names: [String]) -> Bool {
        names.count == 1 && isZip(names[0])
    }

    /// Output file or folder name before non-clobbering numbering (`FileNaming.numbered`).
    /// `hasPicture` says of a film whether there is anything to see in it. Its own name does not tell.
    public static func outputFilename(for kind: FileTransformKind, inputs: [String], prefersPNGForOptimize: Bool = false, hasPicture: Bool? = nil) -> String {
        let first = inputs.first ?? "File"
        let base = shortStem(of: first)
        switch kind {
        case .removeBackground:
            return "\(base)-cutout.png"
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
        case .makeSmaller:
            return "\(base)-small.\(hasPicture ?? !isSound(first) ? "mp4" : "m4a")"
        case .fit25MB:
            return "\(base)-25MB.mp4"
        case .fit8MB:
            return "\(base)-8MB.mp4"
        case .makeGIF:
            return "\(base).gif"
        case .saveSound:
            return "\(base).m4a"
        case .splitPDF:
            return "\(base) pages"
        case .compress:
            return inputs.count == 1 ? "\(base).zip" : "Archive.zip"
        // The words that were read go to the clipboard, not into a file.
        case .extractArchive, .copyText:
            return base
        }
    }

    /// "clip-3.4MB.mp4"
    public static func fittedName(of name: String, in bytes: Int64) -> String {
        "\(shortStem(of: name))-\(bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))).filter { !$0.isWhitespace }).mp4"
    }

    /// Whether the transform writes the picture again in its own place, where one frame cannot stand for all.
    public static func keepsEveryFrame(_ kind: FileTransformKind) -> Bool {
        switch kind {
        case .optimizeImage, .stripMetadata, .removeBackground: true
        case .copyText, .convertToJPEG, .convertToPNG, .mergePDF, .makeSmaller, .fit25MB, .fit8MB, .makeGIF, .saveSound, .splitPDF, .compress, .extractArchive: false
        }
    }

    /// "Report 07.pdf" of 24 pages, so that they stay in order wherever they are listed.
    public static func pageName(of name: String, page: Int, of count: Int) -> String {
        let digits = String(count).count, number = String(page)
        return "\(shortStem(of: name)) \(String(repeating: "0", count: max(0, digits - number.count)))\(number).pdf"
    }

    /// The result with the files that were left as they are: "Saved 40%, 1 animated skipped".
    public static func summary(_ made: String, leaving refusals: [FileTransformRefusal]) -> String {
        let animated = refusals.count { $0 == .animated }, others = refusals.count - animated
        return ([made] + (animated == 0 ? [] : ["\(animated) animated skipped"]) + (others == 0 ? [] : ["\(others) left out"]))
            .joined(separator: ", ")
    }

    /// The one that is told where there are several. That one has no text is no reason why the others could not be read.
    private static func gravest(_ refusals: [FileTransformRefusal]) -> FileTransformRefusal? {
        [.noSpace, .failed, .needsPassword, .notAllowed].first(where: refusals.contains) ?? refusals.first
    }

    /// The same in the two or three words that a tile of the tray has room for.
    public static func shortRefusal(_ kind: FileTransformKind, because refusals: [FileTransformRefusal]) -> String? {
        if refusals.contains(.animated) { return "Can't be animated" }
        if refusals.contains(.noSpace) { return "Disk is full" }
        if refusals.contains(.failed) || refusals.isEmpty {
            return switch kind {
            case .removeBackground, .optimizeImage, .convertToJPEG, .convertToPNG, .stripMetadata: "Images only"
            case .copyText, .mergePDF: "PDFs or images"
            case .makeSmaller, .fit25MB, .fit8MB, .makeGIF, .saveSound: "Doesn't play"
            case .splitPDF: "PDFs only"
            case .compress, .extractArchive: nil
            }
        }
        return switch gravest(refusals) {
        case .needsPassword: "Needs a password"
        case .notAllowed: "Not allowed"
        case .noSubject: "No subject"
        case .small: "Small already"
        case .tooLong: "Too long"
        case .noSound: "No sound"
        case .onePage: "Only one page"
        case .noText, .animated, .noSpace, .failed, nil: "No text"
        }
    }

    /// What the island says when a transform made nothing.
    public static func refusal(_ kind: FileTransformKind, of names: [String], because refusals: [FileTransformRefusal]) -> (title: String, reason: String) {
        let what = names.count == 1 ? AgentText.visible(names[0]) : "\(names.count) files"
        // The reason comes first: beside an open page there is only room for the title.
        /// Those that it holds for, with what is said of one and of several.
        func said(_ refusal: FileTransformRefusal, _ one: String, _ several: String) -> String {
            let count = refusals.count { $0 == refusal }
            return names.count == 1 ? "\(what) \(one)" : count == 1 ? "1 file \(one)" : "\(count) files \(several)"
        }
        if refusals.contains(.animated) {
            return (said(.animated, "is animated", "are animated"), "Only the first frame would be left, so nothing was changed.")
        }
        switch gravest(refusals) {
        case .noSubject: return ("No subject in \(what)", "No person, animal or thing stands out from the background.")
        case .noText: return ("No text in \(what)", "There are no words and no codes that can be read.")
        case .needsPassword: return (said(.needsPassword, "needs a password", "need a password"), "Open it in Preview first, and save it without one.")
        case .notAllowed: return (said(.notAllowed, "is protected", "are protected"), "Its owner allows this only to those who have the password for it.")
        case .noSpace: return ("Not enough space on the disk", "Nothing was made of \(what), and nothing was changed.")
        case .small:
            return names.count == 1 && kind.limit != nil ? ("\(what) fits already", "It is smaller than that as it is.")
                : (said(.small, "is small already", "are small already"), "Any smaller, and it would show.")
        case .tooLong: return (said(.tooLong, "is too long", "are too long"), "Not much of a picture would be left in \((kind.limit ?? 0) / 1_000_000) MB.")
        case .noSound: return ("No sound in \(what)", "There is only a picture to it.")
        case .onePage: return ("\(what) has only one page", "There is nothing to split.")
        case .failed, .animated, nil: break
        }
        let title = switch kind {
        case .removeBackground: "Couldn't cut out \(what)"
        case .copyText: "Couldn't read \(what)"
        case .optimizeImage: "Couldn't optimize \(what)"
        case .convertToJPEG, .convertToPNG: "Couldn't convert \(what)"
        case .stripMetadata: "Couldn't clean \(what)"
        case .mergePDF: "Couldn't make a PDF"
        case .makeSmaller, .fit25MB, .fit8MB: "Couldn't make \(what) smaller"
        case .makeGIF: "Couldn't make a GIF"
        case .saveSound: "Couldn't save the sound"
        case .splitPDF: "Couldn't split \(what)"
        case .compress: "Couldn't zip \(what)"
        case .extractArchive: "Couldn't unzip \(what)"
        }
        let why = switch kind {
        case .extractArchive: "The archive is damaged or needs a password."
        case .copyText: "The file can't be read."
        case .makeSmaller, .fit25MB, .fit8MB, .makeGIF, .saveSound: "The Mac can't play it, or it is protected."
        default: "The file can't be read, or its folder can't be written to."
        }
        return (title, why)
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
