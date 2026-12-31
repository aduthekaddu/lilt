import Foundation

/// At most `limit` blocking jobs at once. Further callers wait in order. A waiter that is
/// cancelled is dropped and never starts, so closing a view cannot leave a growing queue of
/// file reads behind the ones already stuck on a slow path.
///
/// The permit only limits how many run. The job itself is still the caller's, on a queue that
/// is not the cooperative pool, because a stuck read must not pin one of that pool's threads.
public final class AdmissionGate: @unchecked Sendable {
    public let limit: Int

    private let lock = NSLock()
    private var active = 0
    private var waiters: [Ticket] = []

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// How many permits are out.
    public var running: Int { withLock { active } }
    /// How many callers are waiting for a permit.
    public var queued: Int { withLock { waiters.count } }

    /// `true` when this caller holds a permit and must `release` it. `false` when the wait
    /// was cancelled before a permit was free.
    public func acquire() async -> Bool {
        let ticket = Ticket()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                self.enqueue(ticket, resume: { continuation.resume(returning: $0) })
            }
        } onCancel: {
            self.cancel(ticket)
        }
    }

    /// Returns a permit. The oldest waiter, if there is one, takes it.
    public func release() {
        lock.lock()
        guard active > 0 else {
            lock.unlock()
            return
        }
        guard !waiters.isEmpty else {
            active -= 1
            lock.unlock()
            return
        }
        let next = waiters.removeFirst()
        next.state = .running
        let resume = next.resume
        lock.unlock()
        resume?(true)
    }

    private final class Ticket: @unchecked Sendable {
        enum State { case pending, running, cancelled }
        var state: State = .pending
        var resume: (@Sendable (Bool) -> Void)?
    }

    private func enqueue(_ ticket: Ticket, resume: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        ticket.resume = resume
        if ticket.state == .cancelled {
            let resume = ticket.resume
            lock.unlock()
            resume?(false)
            return
        }
        if active < limit {
            active += 1
            ticket.state = .running
            let resume = ticket.resume
            lock.unlock()
            resume?(true)
            return
        }
        waiters.append(ticket)
        lock.unlock()
    }

    private func cancel(_ ticket: Ticket) {
        lock.lock()
        if ticket.state == .running || ticket.state == .cancelled {
            // Already holding a permit, or already told no. The holder releases.
            lock.unlock()
            return
        }
        ticket.state = .cancelled
        if let index = waiters.firstIndex(where: { $0 === ticket }) {
            waiters.remove(at: index)
            let resume = ticket.resume
            lock.unlock()
            resume?(false)
            return
        }
        // Not queued yet. `enqueue` sees `.cancelled` and answers no.
        lock.unlock()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// One gate for each disk, so that a disk which does not answer holds up only its own files. The
/// disk is taken from the path, because asking the system for it would wait for that disk too.
public struct DiskGates: Sendable {
    private let limit: Int
    private var gates: [String: AdmissionGate] = [:]

    /// `limit` jobs at once on each disk.
    public init(limit: Int) { self.limit = limit }

    public mutating func gate(for path: String) -> AdmissionGate {
        let parts = path.split(separator: "/", maxSplits: 2)
        let disk = parts.count > 1 && parts[0] == "Volumes" ? String(parts[1]) : ""
        if let gate = gates[disk] { return gate }
        let gate = AdmissionGate(limit: limit)
        gates[disk] = gate
        return gate
    }
}

/// Whether a cancellable request may be handed to its worker. Submit and cancel run on
/// different threads and can overlap. A cancel before the hand-off skips the submit. A cancel
/// during the hand-off is applied once the hand-off returns, including when the caller has
/// already resumed. A cancel after the hand-off cancels the request. Each of those happens once.
///
/// The caller serializes every call, for example under its own lock. This value has none.
public struct WorkSubmission: Sendable {
    /// What the caller does with the underlying request.
    public enum Step: Equatable, Sendable {
        /// Hand the request to its worker.
        case submit
        /// The worker has the request. Cancel it.
        case cancel
        /// Nothing to do.
        case none
    }

    private var cancelled = false
    private var submitting = false
    private var handedOff = false
    private var cancelSent = false
    private var finished = false

    public init() {}

    /// The caller already resumed, so a later completion must not resume again.
    public var isFinished: Bool { finished }

    /// Begin handing the request off. `.submit` once, from the idle state.
    public mutating func prepare() -> Step {
        guard !cancelled, !submitting, !finished else { return .none }
        submitting = true
        return .submit
    }

    /// The request has been given to its worker. `.cancel` when a cancel arrived before or
    /// during that hand-off and has not been applied yet.
    public mutating func finishedSubmitting() -> Step {
        guard submitting else { return .none }
        handedOff = true
        if cancelled, !cancelSent {
            cancelSent = true
            return .cancel
        }
        return .none
    }

    /// Record a cancel. `.cancel` only once the worker has the request and it has not been
    /// cancelled yet. Before the hand-off, `prepare` or `finishedSubmitting` carries it.
    public mutating func cancel() -> Step {
        cancelled = true
        if handedOff, !cancelSent {
            cancelSent = true
            return .cancel
        }
        return .none
    }

    /// The worker answered, or the caller is giving up. True the first time only.
    public mutating func finish() -> Bool {
        if finished { return false }
        finished = true
        return true
    }
}
