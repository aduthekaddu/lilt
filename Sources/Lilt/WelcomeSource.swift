import Foundation
import LiltCore

/// Shows the welcome (`WelcomeStep`, which holds its rules) as an activity whose peek waits, like a
/// question's. Everything here exists only while there is a step: the activity, the one timer and
/// the hook that tells when the island opens and closes.
@MainActor
final class WelcomeSource: ActivitySource, ActionHandling {
    private var host: ActivityHost?
    private(set) var step: WelcomeStep?
    private var timer: DispatchSourceTimer?
    /// What the step has left of its time, and since when the timer runs, in system uptime.
    private var timeLeft: TimeInterval = 0
    private var runningSince: TimeInterval = 0

    /// What the settings say now: whether resting the pointer opens the island, and the shortcut's keys.
    var opensOnHover: () -> Bool = { true }
    var shortcut: () -> String? = { nil }
    /// Whether a file can be dropped on the island. Without that there is no such step.
    var takesFiles: () -> Bool = { true }
    /// Whether Lilt should be moved to Applications and has not said so yet. Asked just before saying it.
    var asksToMove: () -> Bool = { false }
    /// The note was answered with OK, or its time is over. One that the welcome replaced, or that Lilt
    /// quit under, has not been said and comes again.
    var saidToMove: () -> Void = {}
    /// Tests replace it.
    var timeLimit: (WelcomeStep) -> TimeInterval = { $0.timeLimit }

    /// Whether a timer is pending, for leak checks.
    var isWaiting: Bool { timer != nil }

    func start(_ host: ActivityHost) {
        self.host = host
    }

    func stop() {
        go(to: nil)
    }

    /// Shows the welcome from its first step, also while it is on a later one.
    func show() {
        begin(at: .open)
    }

    /// The welcome's last step alone, for a launch without the welcome.
    func showMoveNote() {
        if asksToMove() { begin(at: .moveToApplications) }
    }

    private func begin(at step: WelcomeStep) {
        host?.follow { [weak self] in self?.islandChanged($0) }
        go(to: step)
    }

    func send(_ event: WelcomeStep.Event) {
        guard let step else { return }
        var next = step.next(after: event, shortcut: shortcut())
        if next == .dropFile, !takesFiles() { next = next?.next(after: .fileLanded, shortcut: shortcut()) }
        guard next != step else { return }
        if step == .moveToApplications { saidToMove() }
        // Nobody is all set with a Lilt that has to be moved.
        go(to: next == .farewell && asksToMove() ? .moveToApplications : next)
    }

    /// The words follow the settings.
    func settingsChanged() {
        send(.shortcutChanged)
        // The shelf was turned off while its step showed: there is nowhere to drop a file.
        if step == .dropFile, !takesFiles() { send(.fileLanded) }
        if let step { publish(step, alert: false) }
    }

    func perform(_ action: String, on id: ActivityID) {
        if action == WelcomeStep.skip.id { send(.skipped) }
    }

    func dismiss(_ id: ActivityID) {
        send(.skipped)
    }

    private func go(to next: WelcomeStep?) {
        step = next
        stopTimer()
        guard let next else {
            host?.follow(nil)
            host?.end(WelcomeStep.activityID)
            return
        }
        timeLeft = timeLimit(next)
        // Whoever reads the last words on the open page needs no pop-up with them afterwards.
        publish(next, alert: next != .farewell || host?.showsButtons(of: WelcomeStep.activityID) != true)
    }

    private func publish(_ step: WelcomeStep, alert: Bool) {
        host?.upsert(step.activity(opensOnHover: opensOnHover(), now: Date()), alert: alert)
    }

    /// The time runs only while the island is closed, on screen and not showing another activity's
    /// pop-up. Opening it is not doing nothing, and a welcome behind a full-screen app or a
    /// question has not been seen.
    private func islandChanged(_ model: IslandModel) {
        let isCovered = model.peek.map { $0 != WelcomeStep.activityID } ?? false
        if model.isExpanded || model.isSuppressed || isCovered { stopTimer() } else { startTimer() }
        if case .expanded(_, let origin) = model.expansion { send(.opened(origin)) }
    }

    private func startTimer() {
        guard timer == nil, step != nil, let host else { return }
        runningSince = host.uptime()
        // Not `asyncAfter`, whose cancelled work still wakes Lilt when its time comes. A length of
        // time on screen, so it pauses while the Mac sleeps.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + max(0, timeLeft), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.send(.timeRanOut) }
        }
        timer.resume()
        self.timer = timer
    }

    /// The step keeps what is left of its time.
    private func stopTimer() {
        guard let timer, let host else { return }
        timeLeft -= host.uptime() - runningSince
        timer.cancel()
        self.timer = nil
    }
}
