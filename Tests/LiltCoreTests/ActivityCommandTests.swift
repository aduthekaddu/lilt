import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// What `lilt activity` does with its arguments, in this process: the payloads it hands to
/// `post` are recorded, so "nothing was sent" is an assertion about a list, not a wait.
@Suite("lilt activity command")
struct ActivityCommandTests {
    private struct Outcome {
        var posted: [String] = []
        var failure: ActivityCommand.Failure?
    }

    private static func run(_ action: String, id: String = "build", _ options: [String: String] = [:]) -> Outcome {
        var outcome = Outcome()
        do {
            try ActivityCommand.run(action: action, id: id, options: options, now: now) { outcome.posted.append($0) }
        } catch {
            outcome.failure = error
        }
        return outcome
    }

    /// One character plus thousands of combining marks: inside every character limit, far over the byte limit.
    private static let oversizedTitle = "a" + String(repeating: "\u{0301}", count: 5000)

    // MARK: Oversized requests

    @Test(arguments: ["start", "update"], [false, true])
    func anOversizedActivityIsRefusedWithAShortMessageAndNothingIsPosted(action: String, quiet: Bool) {
        var options = ["title": Self.oversizedTitle]
        if quiet { options["quiet"] = "1" }
        let outcome = Self.run(action, options)

        #expect(outcome.posted.count == 0)
        let message = outcome.failure?.message ?? ""
        #expect(message.hasPrefix("payload: larger than 4096 bytes"))
        // Short, and never the oversized input itself.
        #expect(message.count < 120)
        #expect(!message.contains("\u{0301}"))
    }

    @Test(arguments: ["start", "update"])
    func anOversizedSubtitleIsRefusedToo(action: String) {
        let outcome = Self.run(action, ["title": "Build", "subtitle": "b" + String(repeating: "\u{0301}", count: 5000)])
        #expect(outcome.posted.count == 0)
        #expect(outcome.failure?.message.hasPrefix("payload: larger than 4096 bytes") == true)
    }

    /// A title of one or two base characters and combining marks (2 bytes, no characters each)
    /// that makes the payload for `start` exactly `bytes` long.
    private static func titleMaking(payloadBytes bytes: Int) -> String {
        let small = run("start", ["title": "a"])
        let base = small.posted.first?.utf8.count ?? 0
        let extra = bytes - base
        // "é" is one byte longer than "a", which fixes the parity when the marks cannot.
        let letter = extra % 2 == 0 ? "a" : "é"
        let marks = (extra - (letter.utf8.count - 1)) / 2
        return letter + String(repeating: "\u{0301}", count: marks)
    }

    @Test func theLimitIsExactlyThePayloadSizeTheReceiverAccepts() throws {
        let atLimit = Self.titleMaking(payloadBytes: ExternalActivityRequest.maximumPayloadBytes)
        #expect(atLimit.count <= 80)
        let accepted = Self.run("start", ["title": atLimit])
        #expect(accepted.failure == nil)
        #expect(accepted.posted.count == 1)
        let payload = try #require(accepted.posted.first)
        #expect(payload.utf8.count == ExternalActivityRequest.maximumPayloadBytes)
        // What the receiver does with it: decode, then build the activity.
        _ = try ExternalActivityRequest.decode(payload).activity(now: now)

        let oneOver = Self.run("start", ["title": Self.titleMaking(payloadBytes: ExternalActivityRequest.maximumPayloadBytes + 1)])
        #expect(oneOver.posted.count == 0)
        #expect(oneOver.failure?.message.hasPrefix("payload: larger than 4096 bytes") == true)
    }

    // MARK: Requests that go out

    @Test func startPostsOneAlertingRequest() throws {
        let outcome = Self.run("start", ["title": "Building", "symbol": "hammer.fill", "progress": "0.3", "client": "ci",
                                         "countdown": "1m", "expires": "1h", "accent": "#FF9500", "priority": "urgent",
                                         "subtitle": "Linking"])
        #expect(outcome.failure == nil)
        let request = try ExternalActivityRequest.decode(try #require(outcome.posted.first))
        #expect(outcome.posted.count == 1)
        #expect(request == ExternalActivityRequest(action: .upsert, id: "build", client: "ci", title: "Building",
                                                   subtitle: "Linking", symbol: "hammer.fill", progress: 0.3, countdown: 60,
                                                   accent: "#FF9500", priority: "urgent", expiresIn: 3600, alert: true))
    }

    @Test(arguments: [("start", "1", false), ("update", nil, false), ("start", nil, true), ("update", "1", false)] as [(String, String?, Bool)])
    func alertsFollowTheActionAndQuiet(action: String, quiet: String?, alerts: Bool) throws {
        var options = ["title": "Building"]
        options["quiet"] = quiet
        let outcome = Self.run(action, options)
        let request = try ExternalActivityRequest.decode(try #require(outcome.posted.first))
        #expect(request.alert == alerts)
    }

    @Test func endPostsOneRequestWithoutAnyOtherField() throws {
        let outcome = Self.run("end", ["client": "ci"])
        #expect(outcome.failure == nil)
        #expect(outcome.posted.count == 1)
        let request = try ExternalActivityRequest.decode(try #require(outcome.posted.first))
        #expect(request == ExternalActivityRequest(action: .end, id: "build", client: "ci"))
    }

    // MARK: Requests that do not

    @Test func updateNeedsATitle() {
        let outcome = Self.run("update", ["progress": "0.5"])
        #expect(outcome.posted.count == 0)
        #expect(outcome.failure?.message == "update needs --title as well (activities are replaced whole)")
    }

    @Test func anUnknownActionPostsNothing() {
        let outcome = Self.run("begin", ["title": "x"])
        #expect(outcome.posted.count == 0)
        #expect(outcome.failure?.message == "unknown action 'begin'")
    }

    @Test(arguments: [
        ["title": "Build", "progress": "lots"],
        ["title": "Build", "progress": "1.5"],
        ["title": "Build", "countdown": "soon"],
        ["title": "Build", "expires": "48h"],
        ["title": "Build", "accent": "orange"],
        ["title": "Build", "priority": "max"],
        ["title": "Build", "symbol": "Not A Symbol"],
        ["title": "   "],
        ["title": String(repeating: "a", count: 81)],
        ["subtitle": "no title"],
    ])
    func aRequestThatBreaksALimitPostsNothing(options: [String: String]) {
        let outcome = Self.run("start", options)
        #expect(outcome.posted.count == 0)
        #expect(outcome.failure != nil)
    }

    @Test func anInvalidIDPostsNothing() {
        #expect(Self.run("end", id: "bad id").posted.count == 0)
        #expect(Self.run("start", id: "bad id", ["title": "x"]).posted.count == 0)
    }

    // MARK: Durations

    @Test(arguments: [("90", 90.0), ("90s", 90), ("5m", 300), ("1h30m", 5400), ("1.5m", 90)] as [(String, Double)])
    func durationsAreRead(text: String, seconds: Double) {
        #expect(CommandDuration.parse(text) == seconds)
    }

    @Test(arguments: ["", "m", "5x", "5m3", "inf", "nan", "1h-1m"])
    func notDurationsAreRefused(text: String) {
        #expect(CommandDuration.parse(text) == nil)
    }
}
