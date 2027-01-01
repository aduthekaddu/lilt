import AppKit
import LiltCore

/// Gives memory back once the island has been closed for a while (`IdleTrim`), and when the Mac goes to
/// sleep. One timer, set when the island closes and gone when it opens or has fired.
@MainActor
final class MemoryTrimmer {
    private var idle = IdleTrim()
    private var timer: Timer?
    private let caches: [() -> Void]
    var now: () -> Date = Date.init

    /// `caches`: each lets go of what nothing on screen needs.
    init(caches: [() -> Void]) {
        self.caches = caches
    }

    deinit { timer?.invalidate() }

    func look(at model: IslandModel) {
        if idle.look(isOpen: model.isExpanded, now: now()) { setTimer() }
    }

    private func setTimer() {
        timer?.invalidate()
        timer = idle.deadline.map { deadline in
            let wait = max(0, deadline.timeIntervalSince(now()))
            let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.timerFired() }
            }
            // The system may do it along with something else it has to wake up for.
            timer.tolerance = wait / 10
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
    }

    func timerFired() {
        timer = nil
        // It is early when the clock was set back in the meantime.
        if idle.check(now: now()) { trim() } else { setTimer() }
    }

    func trim() {
        for empty in caches { empty() }
    }
}
