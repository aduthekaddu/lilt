import Testing
@testable import Lilt

/// Starting and stopping the key tap, driven through a stand-in for macOS.
@MainActor
@Suite("Key tap lifecycle")
struct KeyTapLifecycleTests {
    // MARK: Accessibility

    /// macOS without the permission; counts the prompts it was asked to show.
    private final class Untrusted {
        private(set) var prompts = 0
        var system: KeyTapSystem { KeyTapSystem(isTrusted: { false }, askForTrust: { self.prompts += 1 }) }
    }

    @Test func launchingWithTheSettingOnDoesNotAskForAccessibility() {
        let macOS = Untrusted()
        let replacement = SystemHUDReplacement(system: macOS.system)
        replacement.setWanted(true, mayAsk: false)
        #expect(macOS.prompts == 0)
        #expect(replacement.status == .needsAccessibility)
        replacement.refresh()
        #expect(macOS.prompts == 0)
    }

    @Test func turningTheSettingOnAsksOnce() {
        let macOS = Untrusted()
        let replacement = SystemHUDReplacement(system: macOS.system)
        replacement.setWanted(false, mayAsk: false)
        replacement.setWanted(true, mayAsk: true)
        replacement.refresh()
        #expect(macOS.prompts == 1)
        #expect(replacement.status == .needsAccessibility)
    }
}
