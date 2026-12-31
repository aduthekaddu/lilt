import Testing
@testable import lilt_probe

/// The rule that decides whether a resource sample measured the whole window.
@Suite("Rusage coverage")
struct RusageCoverageTests {
    private func reading(_ t: Double, cpu: UInt64 = 10) -> RusageSnapshot {
        RusageSnapshot(time: t, cpuNanos: cpu, idleWakeups: 0, interruptWakeups: 0, energyNanojoules: 0, footprintBytes: 0)
    }

    private func problem(_ coverage: RusageSampler.Coverage) -> String? {
        RusageSampler.problem(with: coverage, seconds: 60, interval: 1)
    }

    @Test func aFullWindowPasses() {
        #expect(problem(.init(first: reading(0), last: reading(60.01))) == nil)
    }

    @Test func oneMissedIntervalIsAllowed() {
        // A failed first read starts the window one interval late.
        #expect(problem(.init(first: reading(1), last: reading(60), failedReads: 1, firstFailure: 0)) == nil)
        // One failed read mid-window, the process still answering at the end.
        #expect(problem(.init(first: reading(0), last: reading(60), failedReads: 1, firstFailure: 30)) == nil)
    }

    @Test func earlyExitFailsDespiteGoodReads() {
        // Good readings for two seconds, then nothing: the rest of the window is missing.
        let early = problem(.init(first: reading(0), last: reading(2), failedReads: 58, firstFailure: 3))
        #expect(early?.contains("58 reads failed") == true)
        // Few failed reads but too little covered (reads were slow, not failed) still fails.
        #expect(problem(.init(first: reading(0), last: reading(20))) != nil)
    }

    @Test func lastIntervalExitFails() {
        // Only the final read failed, which alone is within the allowance, but the retry after
        // the window failed too: the process exited before the window ended.
        var coverage = RusageSampler.Coverage(first: reading(0), last: reading(59), failedReads: 1, firstFailure: 60)
        #expect(problem(coverage) == nil)
        coverage.unreadableAtEnd = true
        #expect(problem(coverage)?.contains("exited") == true)
    }

    @Test func aReusedPidOrNoReadingsFail() {
        #expect(problem(.init(first: reading(0), last: reading(5), replacedAt: 6))?.contains("reused") == true)
        #expect(problem(.init(failedReads: 61, firstFailure: 0))?.contains("no two readings") == true)
    }
}
