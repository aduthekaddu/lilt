import AppKit
import LiltCore

/// Questions from `lilt ask`, delivered as distributed notifications carrying a JSON
/// `QuestionRequest`, which is validated and limited here. A question stays until the user presses
/// one of its buttons or closes it, or until the process that asks ends.
@MainActor
final class QuestionSource: NSObject, ActivitySource, ActionHandling {
    private struct Question {
        /// The id the asking process made up. Its answer goes out under this id.
        var request: String
        /// The kernel tells when the asking process ends, whatever ended it.
        var asker: ProcessWatch
        var askedAt: TimeInterval
    }

    private var host: ActivityHost?
    private var questions: [ActivityID: Question] = [:]
    private var budget = TokenBucket(capacity: 40, refillPerSecond: 20)
    /// When the question on screen last left the island, in system uptime.
    private var lastClosed = -TimeInterval.infinity
    static let maximumQuestions = 8
    /// A press this soon after a question came, or took the place of another, was aimed at what was
    /// there before: the second half of a double click must not answer the next question.
    static let pressDelay: TimeInterval = 0.5

    /// Tests replace these two.
    var reply: (CommandReply.Outcome, String) -> Void = { CommandReply.post($0, to: $1) }
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    func start(_ host: ActivityHost) {
        self.host = host
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)), name: Notification.Name(QuestionRequest.notificationName), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        for id in Array(questions.keys) { dismiss(id) }
    }

    @objc private func received(_ notification: Notification) {
        // Without an id there is nobody to answer.
        guard notification.isForThisProcess, let request = CommandReply.requestID(in: notification.userInfo) else { return }
        reply(handle(notification.userInfo?[ExternalActivityRequest.payloadKey] as? String ?? "", request: request), request)
    }

    func handle(_ payload: String, request: String) -> CommandReply.Outcome {
        guard budget.take(at: uptime()) else {
            return .refused(reason: "too many requests at once; Lilt takes about \(Int(budget.refillPerSecond)) a second")
        }
        let id = QuestionRequest.activityID(for: request)
        guard questions[id] == nil else { return .refused(reason: "this question is already on the island") }
        guard questions.count < Self.maximumQuestions else {
            return .refused(reason: "Lilt already asks \(Self.maximumQuestions) questions; answer one first")
        }
        do {
            let question = try QuestionRequest.decode(payload)
            var activity = try question.activity(for: request, now: Date())
            let warning = activity.replaceMissingSymbol(with: QuestionRequest.defaultSymbol)
            guard let asker = ProcessWatch(question.process, onEnd: { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.close(id) }
            }) else { return .refused(reason: "the process that asks is not running") }
            host?.upsert(activity, alert: true)
            guard host?.activity(id) != nil else { return .refused(reason: "the island is full") }
            questions[id] = Question(request: request, asker: asker, askedAt: uptime())
            return .asking(process: ProcessInfo.processInfo.processIdentifier, warning: warning)
        } catch {
            return .refused(reason: String(describing: error))
        }
    }

    func perform(_ action: String, on id: ActivityID) {
        guard let button = Int(action), let question = questions[id],
              uptime() - max(question.askedAt, lastClosed) >= Self.pressDelay else { return }
        close(id)
        reply(.pressed(button), question.request)
    }

    func dismiss(_ id: ActivityID) {
        guard let question = close(id) else { return }
        reply(.dismissed, question.request)
    }

    /// Takes the question off the island, so that it can have no other answer.
    @discardableResult
    private func close(_ id: ActivityID) -> Question? {
        guard let question = questions.removeValue(forKey: id) else { return nil }
        if host?.showsButtons(of: id) == true { lastClosed = uptime() }
        host?.end(id)
        return question
    }
}
