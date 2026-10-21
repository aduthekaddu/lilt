import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The app a press is meant for: a window-owner name (an app's display name) or a process id.
enum Owner: CustomStringConvertible {
    case name(String)
    case pid(pid_t)

    var description: String {
        switch self {
        case .name(let name): name
        case .pid(let pid): "pid \(pid)"
        }
    }
}

/// Checks made at the moment the probe presses a mouse button, so a scenario does not click or
/// drag something it did not mean to: another app's window, or a window thumbnail in Mission
/// Control. The input target comes from the accessibility hit test, which follows the window
/// server's routing: transparent, click-through pixels report the window underneath.
///
/// Limits: the check and the press are separate calls, so a window that appears in the few
/// microseconds between them is not caught; `shell` steps run commands and are not checked.
enum PressGuard {
    enum ScreenState: Equatable {
        case clear
        case locked
        case missionControlOpen
        case unknown(String)
    }

    static func screenState() -> ScreenState {
        // While the screen is locked, no app can receive input; say so rather than report a missing target.
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return .unknown("no window server session")
        }
        if (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return .locked }
        // Window names, which identify Mission Control, are only visible with Screen Recording.
        guard CGPreflightScreenCaptureAccess() else { return .unknown("cannot check the screen without Screen Recording") }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        let open = list.contains { ["Spaces Bar", "ExposeShieldWindow"].contains($0[kCGWindowName as String] as? String ?? "") }
        return open ? .missionControlOpen : .clear
    }

    /// Why a press at `point` must not happen, or nil when it would reach `owner`.
    static func refusal(at point: CGPoint, owner: Owner?) -> String? {
        guard let owner else { return "a press needs an owner: pass --owner or --owner-pid, or set owner on the step" }
        switch screenState() {
        case .clear: break
        case .locked: return "the screen is locked"
        case .missionControlOpen: return "Mission Control is open"
        case .unknown(let reason): return reason
        }
        guard AXIsProcessTrusted() else { return "cannot find the input target without Accessibility" }
        var element: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
        var pid: pid_t = 0
        guard error == .success, let element, AXUIElementGetPid(element, &pid) == .success else {
            return "no input target found at \(point)"
        }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        switch owner {
        case .name(let expected) where name == expected: return nil
        case .pid(let expected) where pid == expected: return nil
        default: return "a press at \(point) would reach \(name), not \(owner)"
        }
    }
}
