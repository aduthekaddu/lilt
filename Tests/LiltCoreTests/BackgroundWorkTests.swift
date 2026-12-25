import Foundation
import Testing
@testable import LiltCore

@Suite("Admission gate")
struct AdmissionGateTests {
    @Test func eachDiskHasItsOwnGate() {
        var gates = DiskGates(limit: 4)
        let backup = gates.gate(for: "/Volumes/Backup/a.txt")
        #expect(backup.limit == 4)
        #expect(gates.gate(for: "/Volumes/Backup/folder/b.txt") === backup)
        #expect(gates.gate(for: "/Volumes/Backup 2/a.txt") !== backup)
        let main = gates.gate(for: "/Users/someone/a.txt")
        #expect(main !== backup)
        #expect(gates.gate(for: "/Applications/Volumes/Backup/a.txt") === main)
    }

    @Test func theLimitRunsAndTheRestWait() async {
        let gate = AdmissionGate(limit: 2)
        #expect(await gate.acquire())
        #expect(await gate.acquire())
        #expect(gate.running == 2)
        #expect(gate.queued == 0)

        let waiter = Task { await gate.acquire() }
        #expect(await Self.until { gate.queued == 1 })
        #expect(gate.running == 2)

        gate.release()
        #expect(await waiter.value)
        #expect(gate.running == 2)
        #expect(gate.queued == 0)
        gate.release()
        gate.release()
        #expect(gate.running == 0)
    }

    @Test func aCancelledWaiterNeverStartsAndTheNextOneDoes() async {
        let gate = AdmissionGate(limit: 1)
        #expect(await gate.acquire())
        let first = Task { await gate.acquire() }
        #expect(await Self.until { gate.queued == 1 })
        let second = Task { await gate.acquire() }
        #expect(await Self.until { gate.queued == 2 })

        first.cancel()
        #expect(await first.value == false)
        #expect(gate.queued == 1)
        #expect(gate.running == 1)

        gate.release()
        #expect(await second.value)
        #expect(gate.running == 1)
        #expect(gate.queued == 0)
    }

    @Test func waitersStartInOrder() async {
        let gate = AdmissionGate(limit: 1)
        #expect(await gate.acquire())
        let first = Task { await gate.acquire() }
        #expect(await Self.until { gate.queued == 1 })
        let second = Task { await gate.acquire() }
        #expect(await Self.until { gate.queued == 2 })

        gate.release()
        #expect(await first.value)
        #expect(gate.queued == 1)
        gate.release()
        #expect(await second.value)
        #expect(gate.queued == 0)
    }

    @Test func anExtraReleaseDoesNothing() {
        let gate = AdmissionGate(limit: 1)
        gate.release()
        #expect(gate.running == 0)
        #expect(gate.queued == 0)
    }

    /// Polls until `ready` or a short budget runs out. The gate's queue updates on the waiter task.
    private static func until(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if ready() { return true }
            await Task.yield()
        }
        return false
    }
}

@Suite("Request hand-off")
struct WorkSubmissionTests {
    @Test func cancelBeforeSubmitSkipsTheHandOff() {
        var work = WorkSubmission()
        #expect(work.cancel() == .none)
        #expect(work.prepare() == .none)
        #expect(work.finishedSubmitting() == .none)
    }

    @Test func cancelDuringTheHandOffIsAppliedWhenItReturns() {
        var work = WorkSubmission()
        #expect(work.prepare() == .submit)
        #expect(work.cancel() == .none)
        // The caller can resume while the hand-off is still in progress.
        let finished = work.finish()
        #expect(finished)
        #expect(work.finishedSubmitting() == .cancel)
        #expect(work.finishedSubmitting() == .none)
        let again = work.finish()
        #expect(!again)
    }

    @Test func cancelAfterTheHandOffCancelsOnce() {
        var work = WorkSubmission()
        #expect(work.prepare() == .submit)
        #expect(work.finishedSubmitting() == .none)
        #expect(work.cancel() == .cancel)
        #expect(work.cancel() == .none)
        let finished = work.finish()
        #expect(finished)
        let again = work.finish()
        #expect(!again)
    }

    @Test func aSecondSubmitIsIgnored() {
        var work = WorkSubmission()
        #expect(work.prepare() == .submit)
        #expect(work.prepare() == .none)
        #expect(!work.isFinished)
    }
}
