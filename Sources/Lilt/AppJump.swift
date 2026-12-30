import AppKit
import ApplicationServices
import LiltCore

/// Brings an app in front. For an agent that is its own window: the exact tab where macOS lets Lilt find it, else the right
/// window of the app, else the app.
@MainActor
enum AppJump {
    static func go(to place: AgentPlace, folder: String?) {
        // Asking tmux and a terminal takes a moment, so it does not hold the island up.
        Task.detached(priority: .userInitiated) {
            var tty = place.tty
            if let tmux = place.tmux { tty = Self.select(tmux) ?? tty }
            if let tty, let script = AgentPlace.script(bundleID: place.bundleID, tty: tty),
               Self.run("/usr/bin/osascript", ["-e", script])?.trimmingCharacters(in: .whitespacesAndNewlines) == "true" { return }
            if let folder, let app = NSRunningApplication.runningApplications(withBundleIdentifier: place.bundleID).first {
                raiseWindow(of: app.processIdentifier, naming: folder)
            }
            await activate(place.bundleID)
        }
    }

    static func activate(_ bundleID: String) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        // Lilt is never the active app, and macOS ignores `NSRunningApplication.activate` from an app that is not.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    /// An editor has one window per project, with the project's name in its title. Without the
    /// Accessibility permission the app still comes in front, with the window it used last.
    private nonisolated static func raiseWindow(of process: pid_t, naming folder: String) {
        guard AXIsProcessTrusted() else { return }
        let name = (folder as NSString).lastPathComponent
        let element = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var value: CFTypeRef?
        guard !name.isEmpty, AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], windows.count > 1 else { return }
        let match = windows.first { window in
            // A window does not take over the limit of its app, and the usual one is six seconds.
            AXUIElementSetMessagingTimeout(window, 0.3)
            var title: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success
                && (title as? String)?.localizedCaseInsensitiveContains(name) == true
        }
        if let match { AXUIElementPerformAction(match, kAXRaiseAction as CFString) }
    }

    /// Selects the pane, and returns the tty of the terminal tab that shows its session.
    private nonisolated static func select(_ tmux: AgentPlace.Tmux) -> String? {
        guard let tool = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux", "/usr/bin/tmux"]
            .first(where: FileManager.default.isExecutableFile) else { return nil }
        let server = tmux.socket.map { ["-S", $0] } ?? []
        _ = run(tool, server + ["select-window", "-t", tmux.pane, ";", "select-pane", "-t", tmux.pane])
        guard let session = run(tool, server + ["display-message", "-p", "-t", tmux.pane, "#{session_id}"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !session.isEmpty else { return nil }
        return run(tool, server + ["list-clients", "-t", session, "-F", "#{client_tty}"])?.split(separator: "\n").first.map(String.init)
    }

    /// The output of a command that succeeds.
    private nonisolated static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
