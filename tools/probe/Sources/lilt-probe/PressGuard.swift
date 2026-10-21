import CoreGraphics
import Foundation

/// Checks made before the probe presses a mouse button, so a scenario never clicks or drags
/// something it did not mean to: another app's window, or a window thumbnail in Mission Control.
enum PressGuard {
    /// Why the screen is not safe to press on at all, or nil when it is.
    static func screenRefusal() -> String? {
        // Window names, which identify Mission Control, are only visible with Screen Recording.
        guard CGPreflightScreenCaptureAccess() else { return "cannot check the screen without Screen Recording" }
        let open = onScreenWindows().contains { ["Spaces Bar", "ExposeShieldWindow"].contains($0.name) }
        return open ? "Mission Control is open" : nil
    }

    /// Why a press at `point` must not happen, or nil when the topmost window there belongs to `owner`.
    static func refusal(at point: CGPoint, owner: String?) -> String? {
        guard let owner else { return "a press needs an owner: pass --owner or set owner on the step" }
        if let refusal = screenRefusal() { return refusal }
        let hit = onScreenWindows().first { $0.alpha > 0 && $0.bounds.contains(point) }
        guard let hit else { return "no window under \(point)" }
        return hit.owner == owner ? nil : "the window under \(point) belongs to \(hit.owner), not \(owner)"
    }

    private struct Window {
        var owner: String
        var name: String
        var alpha: Double
        var bounds: CGRect
    }

    /// On-screen windows, front to back.
    private static func onScreenWindows() -> [Window] {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.map { info in
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero
            return Window(owner: info[kCGWindowOwnerName as String] as? String ?? "",
                          name: info[kCGWindowName as String] as? String ?? "",
                          alpha: info[kCGWindowAlpha as String] as? Double ?? 0,
                          bounds: bounds)
        }
    }
}
