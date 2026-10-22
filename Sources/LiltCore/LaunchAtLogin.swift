import Foundation

/// The "Open Lilt at login" switch.
///
/// The login-item service runs only from `userSet`, which is the user's own move.
/// `rollback` shows the real status and leaves the error where it is. Writing that
/// result back onto the control is not another `userSet`, so a failed registration
/// cannot unregister on the way back and wipe the message. The message stays until
/// a later `userSet` succeeds.
public struct LaunchAtLogin: Equatable, Sendable {
    public private(set) var enabled: Bool
    public private(set) var error: String?

    public init(enabled: Bool, error: String? = nil) {
        self.enabled = enabled
        self.error = error
    }

    /// Shows `statusEnabled`. Does not register or unregister, and does not change `error`.
    public mutating func rollback(to statusEnabled: Bool) {
        enabled = statusEnabled
    }

    /// The user moved the switch to `wantsEnabled`. Makes one service call.
    ///
    /// On success the switch shows that choice and the error goes. On failure the
    /// switch rolls back to `statusEnabled()` and the error keeps the message.
    public mutating func userSet(
        _ wantsEnabled: Bool,
        register: () throws -> Void,
        unregister: () throws -> Void,
        statusEnabled: () -> Bool
    ) {
        do {
            if wantsEnabled {
                try register()
            } else {
                try unregister()
            }
            enabled = wantsEnabled
            error = nil
        } catch {
            rollback(to: statusEnabled())
            self.error = error.localizedDescription
        }
    }
}
