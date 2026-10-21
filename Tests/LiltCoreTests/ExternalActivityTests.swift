import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Suite("External activity requests")
struct ExternalActivityTests {
    @Test func validRequestBecomesANamespacedActivity() throws {
        let request = ExternalActivityRequest(action: .upsert, id: "build", client: "ci", title: "Building",
                                              subtitle: "lilt", symbol: "hammer.fill", progress: 0.3,
                                              countdown: 90, accent: "#FF9500", priority: "urgent", expiresIn: 600)
        let activity = try request.activity(now: now)
        #expect(activity.id == "ext:ci/build")
        #expect(activity.priority == .urgent)
        #expect(activity.expiresAt == now.addingTimeInterval(600))
        guard case .generic(let content) = activity.content else {
            Issue.record("expected generic content")
            return
        }
        #expect(content.symbol == "hammer.fill")
        #expect(content.countdownTo == now.addingTimeInterval(90))
        #expect(content.accent == ActivityColor(red: 1, green: 149.0 / 255, blue: 0))
    }

    @Test func roundTripsThroughJSON() throws {
        let request = ExternalActivityRequest(action: .upsert, id: "x", title: "Hello", progress: 1)
        #expect(try ExternalActivityRequest.decode(request.encoded()) == request)
    }

    @Test(arguments: [
        ExternalActivityRequest(action: .upsert, id: "bad id", title: "x"),
        ExternalActivityRequest(action: .upsert, id: "x", client: "../etc", title: "x"),
        ExternalActivityRequest(action: .upsert, id: "x", title: "   "),
        ExternalActivityRequest(action: .upsert, id: "x", title: String(repeating: "a", count: 81)),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", symbol: "Not A Symbol"),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", progress: .nan),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", progress: 1.5),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", countdown: -1),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", accent: "orange"),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", priority: "max"),
        ExternalActivityRequest(action: .upsert, id: "x", title: "x", expiresIn: 1e9),
    ])
    func invalidRequestsAreRejected(request: ExternalActivityRequest) {
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try request.activity(now: now) }
    }

    @Test func oversizedPayloadIsRejectedBeforeParsing() {
        let huge = "{\"action\":\"upsert\",\"id\":\"x\",\"title\":\"" + String(repeating: "a", count: 5000) + "\"}"
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try ExternalActivityRequest.decode(huge) }
    }

    @Test func clientAndIDNeverCollide() throws {
        let a = ExternalActivityRequest(action: .end, id: "c", client: "a.b")
        let b = ExternalActivityRequest(action: .end, id: "b.c", client: "a")
        #expect(try a.activityID() != b.activityID())
    }

    @Test func endOnlyNeedsAnID() throws {
        let request = ExternalActivityRequest(action: .end, id: "build", client: "ci")
        #expect(try request.activityID() == "ext:ci/build")
    }
}
