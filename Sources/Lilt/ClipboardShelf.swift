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

    /// Removes cached clipboard captures older than seven days. Safe to call off the main thread.
    static func pruneExpired(maxAge: TimeInterval = 7 * 86_400, now: Date = Date()) {
        let fm = FileManager.default
        let dir = cacheDirectory
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items {
            guard let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
            if now.timeIntervalSince(modified) > maxAge {
                try? fm.removeItem(at: item)
            }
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
