import AppKit
import Foundation

/// Imports the current system pasteboard into files that can live on Lilt's shelf.
/// File URLs are kept directly; pasted images and text snippets are saved into Lilt's cache folder.
enum ClipboardShelf {
    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.lilt.Lilt/Clipboard", isDirectory: true)
    }

    @MainActor
    static func urlsFromPasteboard(_ pasteboard: NSPasteboard = .general, directory: URL = cacheDirectory) -> [URL] {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty { return files }
        guard let items = pasteboard.pasteboardItems, let first = items.first else { return [] }
        if items.count == 1 { return capture(first, directory: directory) }
        let text = items.compactMap { $0.string(forType: .string) ?? $0.string(forType: .URL) }.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return write(directory, text, "txt", Data(text.utf8))
    }

    @MainActor
    static func capture(_ item: NSPasteboardItem, directory: URL) -> [URL] {
        let plain = item.string(forType: .string)
        let address = item.string(forType: .URL)
        let png = pngData(from: item)
        // A picture copied in a browser comes with its address, and the picture is what was wanted.
        if png == nil, let url = webURL(plain) ?? webURL(address), let host = url.host,
           let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0) {
            let titles = item.propertyList(forType: .init("WebURLsWithTitlesPboardType")) as? [[String]]
            let title = (item.string(forType: .init("public.url-name")) ?? titles?.last?.first)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let part = url.lastPathComponent
            let fallback = part.isEmpty || part == "/" ? host : "\(host) \(part)"
            return write(directory, title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback, "webloc", data)
        }
        if let png {
            let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            return write(directory, "Picture " + stamp, "png", png)
        }

        let rtf = item.data(forType: .rtf)
        let rich = rtf.flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
        guard let text = plain ?? rich?.string ?? address,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        if let rich, let rtf, hasFormatting(rich) { return write(directory, text, "rtf", rtf) }
        return write(directory, text, "txt", Data(text.utf8))
    }

    private static func webURL(_ string: String?) -> URL? {
        guard let text = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    static func link(in file: URL) -> URL? {
        guard file.pathExtension.lowercased() == "webloc",
              let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              size.isRegularFile == true, let bytes = size.fileSize, bytes <= 1_048_576,
              let data = try? Data(contentsOf: file),
              let link = try? PropertyListDecoder().decode([String: String].self, from: data) else { return nil }
        return webURL(link["URL"])
    }

    private static func hasFormatting(_ text: NSAttributedString) -> Bool {
        var formatted = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
            if !traits.intersection([.bold, .italic]).isEmpty || attributes[.link] != nil
                || (attributes[.underlineStyle] as? Int ?? 0) != 0
                || paragraph?.textLists.isEmpty == false || (paragraph?.headerLevel ?? 0) > 0 {
                formatted = true
                stop.pointee = true
            }
        }
        return formatted
    }

    /// What Lilt keeps in its own folder goes with its place on the shelf. A folder goes to the Trash, as somebody may
    /// have put more into it.
    static func discard(_ candidates: Set<String>, in directory: URL, keeping retained: Set<String>, trash: Trash = putInTrash) {
        let protected = Set(retained.map { $0.lowercased() })
        for path in candidates where !protected.contains(path.lowercased()) {
            let file = URL(fileURLWithPath: path, isDirectory: false)
            guard file.deletingLastPathComponent().path == directory.path,
                  let kind = try? file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]) else { continue }
            if kind.isRegularFile == true {
                try? FileManager.default.removeItem(at: file)
            } else if kind.isDirectory == true {
                _ = trash(file)
            }
        }
    }

    /// Takes a file or folder away. False when it is still there.
    typealias Trash = @Sendable (URL) -> Bool

    /// Some disks have no Trash.
    static let putInTrash: Trash = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }

    @MainActor
    private static func pngData(from pasteboard: NSPasteboardItem) -> Data? {
        if let direct = pasteboard.data(forType: .png), !direct.isEmpty { return direct }
        guard let tiff = pasteboard.data(forType: .tiff),
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return png
    }

    private static func write(_ directory: URL, _ name: String, _ ext: String, _ data: Data) -> [URL] {
        let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "/:"))
        let words = String(name.drop(while: \.isWhitespace).prefix(64)).components(separatedBy: separators).filter { !$0.isEmpty }
        let stem = String(words.joined(separator: " ").prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        var base = stem
        while base.utf8.count > 240 { base.removeLast() }
        if base.isEmpty { base = "Note" }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var number = 1
            while true {
                let suffix = number == 1 ? "" : " \(number)"
                let file = directory.appendingPathComponent(String(base.prefix(32 - suffix.count)) + suffix + "." + ext)
                do {
                    try data.write(to: file, options: .withoutOverwriting)
                    return [file]
                } catch CocoaError.fileWriteFileExists {
                    number += 1
                }
            }
        } catch {
            return []
        }
    }
}
