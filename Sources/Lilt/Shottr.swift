import AppKit
import LiltCore

/// Shottr, on a Mac that has it. It takes the screenshots and draws on them, and Lilt leaves both to it. Lilt hands it
/// the pictures it keeps (https://shottr.cc/kb/urlschemes).
struct Shottr {
    static let bundleID = "cc.ffitch.shottr"
    /// The pictures it says it opens.
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif"]

    /// Hands it files or one of its own addresses.
    let open: ([URL]) -> Void

    /// Nil without it. The system answers in a few millionths of a second, so a menu can ask each time.
    @MainActor static var onThisMac: Shottr? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return Shottr { addresses in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(addresses, withApplicationAt: app, configuration: configuration)
        }
    }

    static func opens(_ name: String) -> Bool { extensions.contains(FileTransformPlan.fileExtension(of: name)) }

    func edit(_ files: [URL]) { open(files) }

    /// Takes the picture that is on the clipboard. The history's own file stays out of its hands, as saving would change it.
    func editClipboard() {
        if let address = URL(string: "shottr://load/clipboard") { open([address]) }
    }
}
