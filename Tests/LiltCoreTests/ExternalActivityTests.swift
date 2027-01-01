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

    // The CLI validates with `activity(now:)` (limits counted in characters) and then sends
    // `encoded()`; the receiver rejects a payload over 4096 UTF-8 bytes. A request that passes
    // the first must not fail silently at the second, so `encoded()` has to refuse it.

    private static let byteLimit = 4096

    /// A request whose JSON is exactly `bytes` long and that stays within the character limits
    /// (a title of 80 characters at most), so only its size can make the receiver refuse it.
    /// The title is three or four characters of 1, 2, 3 and 4 bytes followed by combining
    /// marks, which add 2 bytes each to the JSON but no characters. It needs no JSON escaping.
    private static func request(encodedBytes bytes: Int, alert: Bool) throws -> ExternalActivityRequest {
        let empty = try ExternalActivityRequest(action: .upsert, id: "x", title: "", alert: alert).encoded().utf8.count
        let titleBytes = bytes - empty
        let bases = "é日😀"  // 2 + 3 + 4 bytes, an odd total
        // The marks are 2 bytes each, so an "a" corrects the parity when the room left is even.
        let parity = titleBytes % 2 == 0 ? "a" : ""
        let marks = (titleBytes - bases.utf8.count - parity.utf8.count) / 2
        let title = bases + parity + String(repeating: "\u{0301}", count: marks)
        return ExternalActivityRequest(action: .upsert, id: "x", title: title, alert: alert)
    }

    /// Turns `request` into an activity the way the receiver does and checks that the title
    /// arrived whole: nothing about the request is wrong except, possibly, its size.
    private static func expectAccepted(_ request: ExternalActivityRequest, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect((request.title?.count ?? 0) <= 80, sourceLocation: sourceLocation)
        let activity = try request.activity(now: now)
        guard case .generic(let content) = activity.content else {
            Issue.record("expected generic content", sourceLocation: sourceLocation)
            return
        }
        #expect(content.title == request.title, sourceLocation: sourceLocation)
    }

    /// JSON as the encoder writes it, without the size check under test.
    private static func rawJSON(_ request: ExternalActivityRequest) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(request), as: UTF8.self)
    }

    /// Expects `encoded()` to refuse the request with a short `payload` error. Written without
    /// `#expect(throws:)` so a failure reports the size, not the whole oversized payload.
    private func expectPayloadTooLarge(_ request: ExternalActivityRequest, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            let payload = try request.encoded()
            Issue.record("encoded \(payload.utf8.count) bytes without an error", sourceLocation: sourceLocation)
        } catch let error as ExternalActivityRequest.ValidationError {
            guard case .invalid(let field, _) = error else { return }
            #expect(field == "payload", sourceLocation: sourceLocation)
            // Short, and never the oversized input itself.
            #expect(error.description.count < 120, sourceLocation: sourceLocation)
            #expect(!error.description.contains("\u{0301}"), sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    /// Each pair is (title, subtitle) and fits the character limits (80 and 120) while the
    /// encoded request is larger than 4096 bytes.
    private static let wellWithinCharacterLimits: [(title: String, subtitle: String?)] = [
        // The reported case: one character plus thousands of combining marks.
        ("a" + String(repeating: "\u{0301}", count: 5000), nil),
        ("Build", "b" + String(repeating: "\u{0301}", count: 5000)),
        // Each field is under the limit alone; together they are over.
        ("a" + String(repeating: "\u{0301}", count: 1200), "b" + String(repeating: "\u{0301}", count: 1200)),
        // Multibyte: 80 and 120 family emoji are 80 and 120 characters but 25 bytes each.
        (String(repeating: "👨‍👩‍👧‍👦", count: 80), String(repeating: "👨‍👩‍👧‍👦", count: 120)),
    ]

    @Test(arguments: [true, false], Self.wellWithinCharacterLimits.indices)
    func startAndUpdateOverTheEncodedLimitAreRejectedWhileCharacterLimitsPass(alert: Bool, index: Int) throws {
        // `alert` is on for `lilt activity start` and off for `update`/`--quiet`.
        let (title, subtitle) = Self.wellWithinCharacterLimits[index]
        let request = ExternalActivityRequest(action: .upsert, id: "build", title: title, subtitle: subtitle, alert: alert)
        // The character checks the CLI runs first accept it...
        _ = try request.activity(now: now)
        // ...so the serialization step is what must refuse it.
        expectPayloadTooLarge(request)
    }

    @Test(arguments: [true, false])
    func fieldsThatFitTheEncodedLimitAloneStillEncodeAndDecode(alert: Bool) throws {
        let accents = String(repeating: "\u{0301}", count: 1200)
        for request in [
            ExternalActivityRequest(action: .upsert, id: "x", title: "a" + accents, alert: alert),
            ExternalActivityRequest(action: .upsert, id: "x", title: "t", subtitle: "b" + accents, alert: alert),
        ] {
            _ = try request.activity(now: now)
            let payload = try request.encoded()
            #expect(payload.utf8.count < Self.byteLimit)
            #expect(try ExternalActivityRequest.decode(payload) == request)
        }
    }

    @Test(arguments: [true, false])
    func theEncodedLimitIsExactlyTheReceiversLimit(alert: Bool) throws {
        let atLimit = try Self.request(encodedBytes: Self.byteLimit, alert: alert)
        // Within the character limits, so the receiver accepts it as an activity...
        try Self.expectAccepted(atLimit)
        // ...and at exactly 4096 bytes it is written, read and turned into an activity.
        let payload = try atLimit.encoded()
        #expect(payload.utf8.count == Self.byteLimit)
        let decoded = try ExternalActivityRequest.decode(payload)
        #expect(decoded == atLimit)
        try Self.expectAccepted(decoded)

        // One byte more is refused for its size alone: it passes every character limit.
        let oneOver = try Self.request(encodedBytes: Self.byteLimit + 1, alert: alert)
        try Self.expectAccepted(oneOver)
        let oversized = try Self.rawJSON(oneOver)
        #expect(oversized.utf8.count == Self.byteLimit + 1)
        expectPayloadTooLarge(oneOver)
        // The receiver still enforces it by itself, for requests that did not come from `encoded()`.
        #expect(throws: ExternalActivityRequest.ValidationError.self) { try ExternalActivityRequest.decode(oversized) }
    }

    @Test(arguments: [true, false])
    func ordinaryRequestsStillEncodeAndDecode(alert: Bool) throws {
        let request = ExternalActivityRequest(action: .upsert, id: "build", client: "ci",
                                              title: String(repeating: "T", count: 80), subtitle: String(repeating: "s", count: 120),
                                              symbol: "hammer.fill", progress: 0.3, countdown: 90, accent: "#FF9500",
                                              priority: "urgent", expiresIn: 600, alert: alert)
        _ = try request.activity(now: now)
        let payload = try request.encoded()
        #expect(payload.utf8.count < Self.byteLimit)
        #expect(try ExternalActivityRequest.decode(payload) == request)

        let end = ExternalActivityRequest(action: .end, id: "build", client: "ci")
        #expect(try ExternalActivityRequest.decode(end.encoded()) == end)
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
