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
    static func urlsFromPasteboard(_ pasteboard: NSPasteboard = .general, now: Date = Date()) -> [URL] {
        // 1. Direct file URLs copied in Finder or other apps.
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !objects.isEmpty {
            return objects
        }

        // 2. Copied images or screenshots (saved as crisp PNG).
        if let pngData = pngData(from: pasteboard) {
            if let file = writeCacheFile(prefix: "Clip", ext: "png", data: pngData, now: now) {
                return [file]
            }
        }

        // 3. Copied plain text or URL snippets.
        if let text = pasteboard.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               let file = writeCacheFile(prefix: "Note", ext: "txt", data: Data(trimmed.utf8), now: now) {
                return [file]
            }
        }

        return []
    }

    static func discard(_ candidates: Set<String>, in directory: URL, keeping retained: Set<String>) {
        let protected = Set(retained.map { $0.lowercased() })
        for path in candidates where !protected.contains(path.lowercased()) {
            let file = URL(fileURLWithPath: path, isDirectory: false)
            guard file.deletingLastPathComponent().path == directory.path,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    @MainActor
    private static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let direct = pasteboard.data(forType: .png), !direct.isEmpty { return direct }
        guard let tiff = pasteboard.data(forType: .tiff),
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return png
    }

    private static func writeCacheFile(prefix: String, ext: String, data: Data, now: Date) -> URL? {
        let fm = FileManager.default
        let dir = cacheDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HHmmss"
        let stamp = formatter.string(from: now)
        var candidate = dir.appendingPathComponent("\(prefix)-\(stamp).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(prefix)-\(stamp)-\(suffix).\(ext)")
            suffix += 1
        }
        do {
            try data.write(to: candidate, options: .atomic)
            return candidate
        } catch {
            return nil
        }
    }
}
