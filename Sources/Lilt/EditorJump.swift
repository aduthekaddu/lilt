import AppKit
import LiltCore

/// Opens a file an agent changed in the user's editor, at the change where the editor can.
@MainActor
enum EditorJump {
    /// Returns false when the file is not there.
    static func open(_ path: String, line: Int?, near place: AgentPlace?) -> Bool {
        let file = URL(fileURLWithPath: path), workspace = NSWorkspace.shared
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { return false }
        let chosen = workspace.urlForApplication(toOpen: file).flatMap { Bundle(url: $0)?.bundleIdentifier }
        let editor = CodeEditor.pick(place: place?.bundleID, chosen: chosen, open: Set(workspace.runningApplications.compactMap(\.bundleIdentifier)))
        guard let app = workspace.urlForApplication(withBundleIdentifier: editor.bundleID) ?? workspace.urlForApplication(withBundleIdentifier: CodeEditor.textEdit.bundleID) else { return false }
        switch editor.opening(path, line: line) {
        case .address(let address): hand(address, to: app)
        case .file(let file): hand(file, to: app)
        case .command(let tool, let arguments):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.terminationHandler = { ended in
                // `xed` belongs to the developer tools, which can be set to a place without Xcode.
                if ended.terminationStatus != 0 { Task { @MainActor in hand(file, to: app) } }
            }
            if (try? process.run()) == nil { hand(file, to: app) }
        }
        return true
    }

    /// The app is named, so no other one that knows the file or the address gets it.
    private static func hand(_ address: URL, to app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([address], withApplicationAt: app, configuration: configuration)
    }
}
