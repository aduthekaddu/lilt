import Foundation
import Testing
@testable import LiltCore

@Suite("Open at login")
struct LaunchAtLoginTests {
    private final class Script {
        enum Call: Equatable {
            case register
            case unregister
        }

        var calls: [Call] = []
        var reported: LoginItemStatus = .notRegistered
        var registerFailure: String?
        var unregisterFailure: String?
        /// Left as the reported status by a call, including one that then throws.
        var reportedAfterCall: LoginItemStatus?

        func register() throws {
            calls.append(.register)
            if let reportedAfterCall {
                reported = reportedAfterCall
            } else if registerFailure == nil {
                reported = .enabled
            }
            if let registerFailure { throw Failure(registerFailure) }
        }

        func unregister() throws {
            calls.append(.unregister)
            if let reportedAfterCall {
                reported = reportedAfterCall
            } else if unregisterFailure == nil {
                reported = .notRegistered
            }
            if let unregisterFailure { throw Failure(unregisterFailure) }
        }

        func status() -> LoginItemStatus { reported }

        func apply(_ wantsEnabled: Bool, to toggle: inout LaunchAtLogin) {
            toggle.userSet(wantsEnabled, register: register, unregister: unregister, status: status)
        }
    }

    private struct Failure: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static let approvalLine = "macOS needs approval in System Settings."

    @Test func approvalPendingTurnsTheSwitchOn() {
        var toggle = LaunchAtLogin(status: .notRegistered)
        toggle.refresh(status: { .requiresApproval })
        #expect(toggle.enabled)
        #expect(toggle.status.approvalMessage == Self.approvalLine)
        #expect(toggle.error == nil)
    }

    @Test func anOutsideChangeShowsOnRefresh() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(status: .notRegistered)
        script.apply(true, to: &toggle)
        script.reported = .requiresApproval
        toggle.refresh(status: script.status)
        #expect(script.calls == [.register])
        #expect(toggle.enabled)
        #expect(toggle.status == .requiresApproval)
        #expect(toggle.status.approvalMessage == Self.approvalLine)
        #expect(toggle.error == "Could not open at login")
    }

    @Test func aFailedRegisterKeepsTheErrorAndTheToggleOff() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(status: .notRegistered)
        script.apply(true, to: &toggle)
        #expect(toggle.enabled == false)
        #expect(toggle.status == .notRegistered)
        #expect(toggle.error == "Could not open at login")
        #expect(script.calls == [.register])
    }

    /// A failed attempt keeps its message, and the switch shows the status read after the call.
    @Test func aFailedUnregisterKeepsItsError() {
        let script = Script()
        script.reported = .enabled
        script.unregisterFailure = "Could not turn off opening at login"
        script.reportedAfterCall = .requiresApproval
        var toggle = LaunchAtLogin(status: .enabled)
        script.apply(false, to: &toggle)
        #expect(script.calls == [.unregister])
        #expect(toggle.error == "Could not turn off opening at login")
        #expect(toggle.status == .requiresApproval)
        #expect(toggle.enabled)
        #expect(toggle.status.approvalMessage == Self.approvalLine)
    }

    @Test func aLaterSuccessfulToggleClearsTheError() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(status: .notRegistered)
        script.apply(true, to: &toggle)
        script.registerFailure = nil
        script.apply(true, to: &toggle)
        #expect(toggle.enabled == true)
        #expect(toggle.status == .enabled)
        #expect(toggle.status.approvalMessage == nil)
        #expect(toggle.error == nil)
        #expect(script.calls == [.register, .register])
    }

    /// Register reported success, and the status read afterwards is what the switch shows.
    @Test func aSuccessfulChangeShowsTheStatusReadAfterwards() {
        let script = Script()
        script.reportedAfterCall = .requiresApproval
        var toggle = LaunchAtLogin(status: .notRegistered)
        script.apply(true, to: &toggle)
        #expect(script.calls == [.register])
        #expect(toggle.status == .requiresApproval)
        #expect(toggle.enabled)
        #expect(toggle.status.approvalMessage == Self.approvalLine)
        #expect(toggle.error == nil)
    }

    @Test func theDebugOverrideReadsRequiresApprovalWithoutTheService() throws {
        let arguments = ["Lilt", "-LiltDebugLoginStatus", "requiresApproval"]
        let status = DebugLoginStatus.resolved(debugInterface: true, arguments: arguments) {
            Issue.record("status read called the service")
            return .notRegistered
        }
        #expect(status == .requiresApproval)
        try DebugLoginStatus.callService({
            Issue.record("a login change called the service")
        }, debugInterface: true, arguments: arguments)
    }

    @Test func theDebugOverrideIsIgnoredUnlessTheDebugInterfaceIsOn() throws {
        let arguments = ["Lilt", "-LiltDebugLoginStatus", "requiresApproval"]
        var reads = 0
        let status = DebugLoginStatus.resolved(debugInterface: false, arguments: arguments) {
            reads += 1
            return .enabled
        }
        #expect(status == .enabled)
        #expect(reads == 1)
        var calls = 0
        try DebugLoginStatus.callService({ calls += 1 }, debugInterface: false, arguments: arguments)
        #expect(calls == 1)
        #expect(DebugLoginStatus.override(debugInterface: true, arguments: ["Lilt"]) == nil)
        #expect(DebugLoginStatus.override(debugInterface: true, arguments: ["Lilt", "-LiltDebugLoginStatus", "enabled"]) == nil)
        #expect(DebugLoginStatus.override(debugInterface: true, arguments: ["Lilt", "-LiltDebugLoginStatus"]) == nil)
        var plainReads = 0
        let plain = DebugLoginStatus.resolved(debugInterface: true, arguments: ["Lilt"]) {
            plainReads += 1
            return .notFound
        }
        #expect(plain == .notFound)
        #expect(plainReads == 1)
    }
}
