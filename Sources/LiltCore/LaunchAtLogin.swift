import Foundation

/// The "Open Lilt at login" switch.
///
/// The login-item service runs only from `userSet`, which is the user's own move.
/// `refresh` shows a status read from outside and leaves the error where it is, so a
/// change made in System Settings updates the switch without registering or
/// unregistering. `userSet` shows the status read after its call, whether that call
/// succeeded or failed. On failure the message stays. It stays until a later `userSet`
/// succeeds, and that success shows the status read after the call.
public struct LaunchAtLogin: Equatable, Sendable {
    public private(set) var status: LoginItemStatus
    public private(set) var error: String?

    /// The switch is on when the item is enabled or waiting for approval.
    public var enabled: Bool { status.isOn }

    public init(status: LoginItemStatus, error: String? = nil) {
        self.status = status
        self.error = error
    }

    /// Shows `status()`. Does not register or unregister, and does not change `error`.
    public mutating func refresh(status: () -> LoginItemStatus) {
        self.status = status()
    }

    /// The user moved the switch to `wantsEnabled`. Makes one service call, then shows
    /// `status()` whether that call succeeded or failed.
    ///
    /// On success the error goes. On failure the error keeps the message.
    public mutating func userSet(
        _ wantsEnabled: Bool,
        register: () throws -> Void,
        unregister: () throws -> Void,
        status: () -> LoginItemStatus
    ) {
        do {
            if wantsEnabled {
                try register()
            } else {
                try unregister()
            }
            self.status = status()
            error = nil
        } catch {
            self.status = status()
            self.error = error.localizedDescription
        }
    }
}

/// What macOS reports for this app's login item. `requiresApproval` is on: the item is
/// registered, and System Settings is waiting for the user to allow it.
public enum LoginItemStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound

    public var isOn: Bool {
        switch self {
        case .enabled, .requiresApproval: true
        case .notRegistered, .notFound: false
        }
    }

    /// The line under the switch while macOS is waiting for approval.
    public var approvalMessage: String? {
        switch self {
        case .requiresApproval: "macOS needs approval in System Settings."
        case .notRegistered, .enabled, .notFound: nil
        }
    }
}

/// A debug launch can show the approval line without registering a login item.
/// It takes effect only while the `LiltDebugInterface` default is on, and only for
/// `-LiltDebugLoginStatus requiresApproval`. Any other launch reads the real service.
public enum DebugLoginStatus {
    public static let argumentName = "LiltDebugLoginStatus"

    public static func override(debugInterface: Bool, arguments: [String]) -> LoginItemStatus? {
        guard debugInterface else { return nil }
        guard argumentValue(named: argumentName, in: arguments) == "requiresApproval" else { return nil }
        return .requiresApproval
    }

    /// The debug status when this launch forces one. Otherwise `service()`, which is not called
    /// for the forced status.
    public static func resolved(
        debugInterface: Bool,
        arguments: [String],
        service: () -> LoginItemStatus
    ) -> LoginItemStatus {
        if let override = override(debugInterface: debugInterface, arguments: arguments) {
            return override
        }
        return service()
    }

    /// Runs `service` unless this launch forces a debug status. The forced status never
    /// registers or unregisters.
    public static func callService(
        _ service: () throws -> Void,
        debugInterface: Bool,
        arguments: [String]
    ) throws {
        guard override(debugInterface: debugInterface, arguments: arguments) == nil else { return }
        try service()
    }

    private static func argumentValue(named name: String, in arguments: [String]) -> String? {
        let flag = "-" + name
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex else { return nil }
        let value = arguments[next]
        guard !value.hasPrefix("-") else { return nil }
        return value
    }
}
