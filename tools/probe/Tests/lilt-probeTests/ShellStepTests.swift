import Foundation
import Testing
@testable import lilt_probe

/// Shell steps run in their own process group, so a timeout stops everything they started.
/// These run only /bin/sh with `true`, `exit` and `sleep`, with short timeouts.
@Suite("Shell steps")
struct ShellStepTests {
    @Test func exitStatusIsReported() {
        #expect(ShellStep.run("true", timeout: 5, grace: 1) { _ in } == .exited(0))
        #expect(ShellStep.run("exit 7", timeout: 5, grace: 1) { _ in } == .exited(7))
        #expect(ShellStep.run("kill -KILL $$", timeout: 5, grace: 1) { _ in } == .signalled(SIGKILL))
    }

    @Test func theStepLeadsItsOwnGroup() {
        var group: pid_t = 0
        _ = ShellStep.run("true", timeout: 5, grace: 1) { group = $0 }
        #expect(group > 0)
        #expect(group != getpgrp())
    }

    @Test func timeoutKillsGroupIgnoringTerm() {
        // The shell ignores SIGTERM and leaves a background child: only SIGKILL to the group ends both.
        var group: pid_t = 0
        let start = Clock.now()
        let outcome = ShellStep.run("trap '' TERM; sleep 30 & sleep 30", timeout: 0.3, grace: 0.3) { group = $0 }
        #expect(outcome == .timedOut(stopped: true))
        #expect(Clock.now() - start < 5)
        #expect(killpg(group, 0) == -1 && errno == ESRCH)
    }

    @Test func aTimeoutStopsAStepThatHonoursTerm() {
        var group: pid_t = 0
        #expect(ShellStep.run("sleep 30", timeout: 0.3, grace: 2) { group = $0 } == .timedOut(stopped: true))
        #expect(killpg(group, 0) == -1 && errno == ESRCH)
    }
}
