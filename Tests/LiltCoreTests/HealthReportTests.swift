import Foundation
import Testing
@testable import LiltCore

@Suite("lilt doctor")
struct HealthReportTests {
    private let report = HealthReport(version: "1.2.0 (3)", process: 42, checks: [
        .island(on: "Built-in Display", hasNotch: true, hidden: []),
        .nowPlaying(isOn: true, .working),
        .accessibility(isWanted: true, isGranted: false, on: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)),
        .calendar(isOn: false, isGranted: false),
        .agents(isOn: true, isListening: true, socket: "/tmp/lilt.sock", connected: ["Claude Code"], outdated: []),
    ])

    private func doctor(_ arguments: [String] = [], answer: CommandReply.Outcome?) throws -> LiltCommand.Report {
        let parsed = try CommandLineOptions.parse(["doctor"] + arguments)
        try parsed.checkOptions()
        return try LiltCommand.run(positional: parsed.positional, options: parsed.options, target: nil, lookup: { .known([42]) }, now: Date(),
                                   usage: "", send: { delivery, _ in answer.flatMap { delivery.isAnswered(by: $0) ? $0 : nil } })
    }

    @Test func oneLineForEachPart() throws {
        let outcome = try doctor(answer: .health(report))
        #expect(outcome.output == """
        Lilt 1.2.0 (3), process 42
        ok       island         Shown at the notch of Built-in Display.
        ok       now playing    The media helper answers.
        failed   accessibility  Not granted, so macOS shows its own volume and brightness display. \
        Allow Lilt in System Settings > Privacy & Security > Accessibility.
        off      calendar       Upcoming events are turned off.
        ok       agents         Listening. Connected: Claude Code.
        """)
        #expect(outcome.status == 1, "something that is turned on does not work")
    }

    @Test func theMirrorSaysWhetherLiltHasACameraOn() {
        func check(_ fault: MirrorFault? = nil, hasCameraOn: Bool = false, tookToStop: TimeInterval? = nil) -> HealthReport.Check { .mirror(isOn: true, fault: fault, hasCameraOn: hasCameraOn, tookToStop: tookToStop) }
        #expect(HealthReport.Check.mirror(isOn: false, fault: .refused, hasCameraOn: false, tookToStop: nil).status == .off)
        #expect(check(.refused).status == .failed && check(.refused).detail.contains("System Settings"))
        // There the user's own settings have no say.
        #expect(check(.restricted).status == .failed && !check(.restricted).detail.contains("System Settings"))
        #expect(check(hasCameraOn: true, tookToStop: 0.1).detail == "Lilt has a camera on now, for its mirror.")
        #expect(check() == .init("mirror", .ok, "Lilt has no camera on."))
        #expect(check(tookToStop: 0.0612) == .init("mirror", .ok, "Lilt has no camera on. The last one was off 62 ms after its page closed."))
        #expect(check(tookToStop: 0.31).status == .warning)
    }

    @Test func allIsWell() throws {
        var report = report
        report.checks.removeAll { $0.status == .failed }
        #expect(try doctor(answer: .health(report)).status == 0)
    }

    @Test func scriptsGetJSON() throws {
        let output = try #require(try doctor(["--json"], answer: .health(report)).output)
        #expect(try JSONDecoder().decode(HealthReport.self, from: Data(output.utf8)) == report)
    }

    @Test func itSurvivesTheWayFromLiltToTheCommand() throws {
        #expect(CommandReply.outcome(in: try CommandReply(.health(report)).userInfo()) == .health(report))
    }

    @Test func aLiltThatDoesNotAnswerIsNotCalledHealthy() {
        #expect(throws: LiltCommand.Refusal.self) { try doctor(answer: nil) }
        #expect(throws: LiltCommand.Refusal.self) { try doctor(answer: .refused(reason: "unknown")) }
    }

    @Test func madeUpTextStaysOnItsLine() throws {
        let report = HealthReport(version: "1\u{1B}[2J", process: 1, checks: [.init("a\nb", .ok, "c\u{7}\nd")])
        let output = try #require(try doctor(answer: .health(report)).output)
        #expect(output.split(separator: "\n").count == 2)
        #expect(!output.unicodeScalars.contains { $0.value == 0x1B || $0.value == 7 })
    }

    @Test(arguments: [
        (MediaBridgeHealth.working, HealthReport.Check.Status.ok), (.starting, .warning), (.restarting(failures: 1), .warning),
        (.restarting(failures: 3), .failed), (.refused, .failed), (.missing, .failed),
    ])
    func theHelpersHealthDecidesTheStatus(health: MediaBridgeHealth, status: HealthReport.Check.Status) {
        #expect(HealthReport.Check.nowPlaying(isOn: true, health).status == status)
        #expect(HealthReport.Check.nowPlaying(isOn: false, health).status == .off, "Nothing runs, so nothing can be wrong.")
    }

    @Test func itNamesThePermissionAsThisMacDoes() {
        let check = HealthReport.Check.accessibility(isWanted: true, isGranted: false, on: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
        #expect(check.detail.hasSuffix("Privacy & Security > System & App Protection Override."))
    }

    @Test func agentsAndTheIslandTellWhatIsWrong() {
        #expect(HealthReport.Check.agents(isOn: true, isListening: false, socket: "/s", connected: [], outdated: []).status == .failed)
        #expect(HealthReport.Check.agents(isOn: true, isListening: true, socket: "/s", connected: ["A"], outdated: ["B"]).status == .warning)
        #expect(HealthReport.Check.agents(isOn: false, isListening: false, socket: "/s", connected: [], outdated: []).status == .off)
        #expect(HealthReport.Check.island(on: nil, hasNotch: false, hidden: []).status == .failed)
        #expect(HealthReport.Check.island(on: "X", hasNotch: false, hidden: [.fullscreen]).detail
            == "Hidden now (fullscreen), otherwise at the top of X, which has no notch.")
    }
}
