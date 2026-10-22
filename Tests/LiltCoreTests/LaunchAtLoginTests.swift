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
        var enabled = false
        var registerFailure: String?

        func register() throws {
            calls.append(.register)
            if let registerFailure { throw Failure(registerFailure) }
            enabled = true
        }

        func unregister() throws {
            calls.append(.unregister)
            enabled = false
        }

        func statusEnabled() -> Bool { enabled }

        func apply(_ wantsEnabled: Bool, to toggle: inout LaunchAtLogin) {
            toggle.userSet(wantsEnabled, register: register, unregister: unregister, statusEnabled: statusEnabled)
        }
    }

    private struct Failure: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    @Test func aFailedRegisterKeepsTheErrorAndTheToggleOff() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(enabled: false)
        script.apply(true, to: &toggle)
        #expect(toggle.enabled == false)
        #expect(toggle.error == "Could not open at login")
        #expect(script.calls == [.register])
    }

    /// Turning the switch back to the real status is `rollback`, not another `userSet`.
    /// `userSet(false)` would unregister, and a successful unregister would clear the error.
    @Test func aRollbackDoesNotCallTheService() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(enabled: false)
        script.apply(true, to: &toggle)
        toggle.rollback(to: script.statusEnabled())
        #expect(script.calls == [.register])
        #expect(toggle.enabled == false)
        #expect(toggle.error == "Could not open at login")
    }

    @Test func aLaterSuccessfulToggleClearsTheError() {
        let script = Script()
        script.registerFailure = "Could not open at login"
        var toggle = LaunchAtLogin(enabled: false)
        script.apply(true, to: &toggle)
        script.registerFailure = nil
        script.apply(true, to: &toggle)
        #expect(toggle.enabled == true)
        #expect(toggle.error == nil)
        #expect(script.calls == [.register, .register])
    }
}
