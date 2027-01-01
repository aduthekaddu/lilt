import Foundation
import Testing
@testable import Lilt
@testable import LiltCore

/// The source with a real helper process, a small script in place of the one that reads what plays.
@MainActor
@Suite(.serialized)
final class MediaHelperTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-helper-\(UUID().uuidString)")
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func start(_ script: String) throws -> NowPlayingSource {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let helper = folder.appendingPathComponent("helper")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let source = NowPlayingSource(artwork: ArtworkProvider(), helper: helper)
        source.start(ActivityHost(controller: controller))
        return source
    }

    /// The end of the helper and its last words come to Lilt on separate ways. A refusal that came second was
    /// dropped, and Lilt then started a helper that macOS does not want again and again. Here the words are late
    /// because something that the helper started says them.
    @Test func aRefusalCountsAlsoWhenItComesAfterTheHelpersEnd() async throws {
        let source = try start(#"(sleep 0.3; echo '{"type":"error","message":"no"}') &"#)
        defer { source.stop() }
        await until { source.status.health != .starting }
        #expect(source.status.health == .refused)
    }

    @Test func aHelperThatEndsIsStartedAgain() async throws {
        let source = try start("exit 0")
        defer { source.stop() }
        await until { source.status.health != .starting }
        #expect(source.status.health == .restarting(failures: 1))
    }

    /// A new helper has fifteen seconds for its first answer. `lilt doctor` waits three.
    @Test func aCheckIsAnsweredBeforeTheCommandGivesUp() async throws {
        let source = try start("exec sleep 30")
        defer { source.stop() }
        let asked = ContinuousClock.now
        var answered: ContinuousClock.Instant?
        source.check { answered = .now }
        await until(looks: 400) { answered != nil }
        let wait = try #require(answered) - asked
        #expect(wait < .seconds(NowPlayingSession.answerWithin + CommandReply.timeout))
        #expect(source.status.health == .starting)
    }

    /// The time of an earlier check ran out in the middle of the next one, which then counted as answered.
    @Test func eachCheckHasItsOwnTime() async throws {
        // Answers what it is asked at its start and the first check, and hangs over the second.
        let source = try start(#"for i in 1 2; do read line; echo '{"type":"pong"}'; done; exec sleep 30"#)
        defer { source.stop() }
        var first = false, second = false
        source.check { first = true }
        await until { first }
        #expect(source.status.health == .working)
        try await Task.sleep(for: .seconds(1))
        source.check { second = true }
        await until(looks: 400) { second }
        #expect(source.status.health == .restarting(failures: 1))
    }
}
