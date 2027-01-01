import AppKit
import LiltCore

/// Shottr, on a Mac that has it. It takes the screenshots and draws on them, and Lilt leaves both to it. Lilt hands it
/// the pictures it keeps. It always hands over files: the addresses Shottr has for other apps work only once they are
/// turned on in its settings.
struct Shottr {
    static let bundleID = "cc.ffitch.shottr"
    /// The pictures it says it opens.
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif"]

    let open: ([URL]) -> Void

    /// Nil without it. The system answers in a few millionths of a second, so a menu can ask each time.
    @MainActor static var onThisMac: Shottr? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return Shottr { files in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(files, withApplicationAt: app, configuration: configuration)
        }
    }

    static func opens(_ name: String) -> Bool { extensions.contains(FileTransformPlan.fileExtension(of: name)) }

    func edit(_ files: [URL]) { open(files) }

    /// Saving there changes the file it has, so a picture of the clipboard history goes as a copy. macOS clears away the
    /// temporary folder. When the picture is gone nothing opens, as with Copy.
    func edit(copyOf picture: URL) {
        let files = FileManager.default
        guard let folder = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: picture, create: true) else { return }
        let copy = folder.appendingPathComponent("Copied picture.\(picture.pathExtension)")
        do {
            try files.copyItem(at: picture, to: copy)
            open([copy])
        } catch {
            try? files.removeItem(at: folder)
        }
    }
}
