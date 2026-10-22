import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// What `lilt` sends, and what it refuses, without a Lilt process. `running` is the seam:
/// the ids passed in are the Lilts the command can see.
@Suite("lilt command receiver")
struct LiltCommandTests {
    private struct Outcome {
        var sent: [LiltCommand.Delivery] = []
        var refusal: LiltCommand.Refusal?
    }

    private static func run(_ arguments: [String], target: Int32? = nil, running: Set<Int32> = []) -> Outcome {
        let parsed = try! CommandLineOptions.parse(arguments)
        var outcome = Outcome()
        do {
            try LiltCommand.run(positional: parsed.positional, options: parsed.options, target: target, running: { running },
                               now: now, usage: "USAGE") { outcome.sent.append($0) }
        } catch {
            outcome.refusal = error
        }
        return outcome
    }

    /// One character plus thousands of combining marks: inside every character limit, far over the byte limit.
    private static let oversizedTitle = "a" + String(repeating: "\u{0301}", count: 5000)

    private static let absent = "Lilt is not running. Open Lilt, then try again."

    private static func absent(pid: Int32) -> String {
        "Lilt is not running at pid \(pid). Open Lilt, then try again."
    }

    /// Commands that post a notification. `object` is what the island command carries.
    /// Activity commands carry a payload instead, checked against `ActivityCommand`.
    struct Script: Sendable, CustomTestStringConvertible {
        var name: String
        var arguments: [String]
        var object: String?
        var waitsForDebugState = false
        var testDescription: String { name }
    }

    private static let scripts: [Script] = [
        Script(name: "activity start", arguments: ["activity", "start", "build", "--title", "Building", "--symbol", "hammer.fill", "--progress", "0.2"]),
        Script(name: "activity update", arguments: ["activity", "update", "build", "--title", "Building", "--subtitle", "Linking", "--progress", "0.8"]),
        Script(name: "activity end", arguments: ["activity", "end", "build", "--client", "ci"]),
        Script(name: "timer", arguments: ["timer", "5m", "Tea"], object: "timer:300:Tea"),
        Script(name: "timer label", arguments: ["timer", "1h30m", "Deep", "work"], object: "timer:5400:Deep work"),
        Script(name: "open", arguments: ["open"], object: "expand"),
        Script(name: "expand", arguments: ["expand"], object: "expand"),
        Script(name: "close", arguments: ["close"], object: "collapse"),
        Script(name: "collapse", arguments: ["collapse"], object: "collapse"),
        Script(name: "toggle", arguments: ["toggle"], object: "toggle"),
        Script(name: "settings", arguments: ["settings"], object: "settings"),
        Script(name: "state", arguments: ["state"], object: "state", waitsForDebugState: true),
    ]

    @Test func theTwoFailuresUseDifferentStatuses() {
        #expect(LiltCommand.usageStatus == 2)
        #expect(LiltCommand.notRunningStatus == 1)
    }

    @Test func theAudienceNamesThePidItWasAskedAbout() {
        #expect(LiltAudience.resolve(target: nil, running: []) == .absent(pid: nil))
        #expect(LiltAudience.resolve(target: nil, running: [4, 9]) == .running([4, 9]))
        #expect(LiltAudience.resolve(target: 4, running: [4, 9]) == .running([4]))
        #expect(LiltAudience.resolve(target: 3, running: [4, 9]) == .absent(pid: 3))
        #expect(LiltAudience.resolve(target: 3, running: []) == .absent(pid: 3))
        #expect(LiltAudience.absent(pid: nil).refusal == Self.absent)
        #expect(LiltAudience.absent(pid: 4242).refusal == Self.absent(pid: 4242))
        #expect(LiltAudience.running([4]).refusal == nil)
    }

    // MARK: Nothing is listening

    @Test(arguments: scripts)
    func noLiltRefusesEverySendingCommand(script: Script) {
        let outcome = Self.run(script.arguments)
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent, status: LiltCommand.notRunningStatus))
    }

    @Test(arguments: scripts)
    func aNamedPidThatIsNotALiltRefusesEverySendingCommand(script: Script) {
        let outcome = Self.run(script.arguments, target: 4242, running: [7])
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent(pid: 4242), status: LiltCommand.notRunningStatus))
    }

    @Test(arguments: scripts)
    func aMissingNamedPidRefusesTheSameWay(script: Script) {
        let outcome = Self.run(script.arguments, target: 2147483646, running: [])
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.message == Self.absent(pid: 2147483646))
        #expect(outcome.refusal?.status == 1)
    }

    // MARK: A Lilt is listening

    @Test(arguments: scripts)
    func aRunningLiltIsSentTheSameRequest(script: Script) throws {
        let broadcast = Self.run(script.arguments, running: [8, 9])
        let addressed = Self.run(script.arguments, target: 8, running: [8, 9])
        let delivery = try #require(broadcast.sent.first)
        #expect(broadcast.refusal == nil)
        #expect(broadcast.sent.count == 1)
        #expect(addressed.sent == [delivery])
        #expect(delivery.object == script.object)
        #expect(delivery.waitsForDebugState == script.waitsForDebugState)
        #expect(delivery.userInfo[CommandAddress.key] == nil)

        if script.arguments.first == "activity" {
            let parsed = try CommandLineOptions.parse(script.arguments)
            var payload = ""
            try ActivityCommand.run(action: parsed.positional[1], id: parsed.positional[2], options: parsed.options, now: now) {
                payload = $0
            }
            #expect(delivery.name == ExternalActivityRequest.notificationName)
            #expect(delivery.userInfo == [ExternalActivityRequest.payloadKey: payload])
        } else if script.arguments.first == "state" {
            #expect(delivery.name == "dev.lilt.debug")
            #expect(delivery.userInfo.isEmpty)
        } else {
            #expect(delivery.name == "dev.lilt.command")
            #expect(delivery.userInfo.isEmpty)
        }
    }

    // MARK: A wrong command still wins

    @Test(arguments: [
        ["activity", "start", "build"],
        ["activity", "update", "build", "--progress", "0.2"],
        ["activity", "end", "bad id"],
        ["activity", "start", "build", "extra", "--title", "Hi"],
        ["activity"],
        ["timer", "soon"],
        ["timer"],
        ["nope"],
    ])
    func aWrongCommandIsAUsageErrorEvenWhenNoLiltIsRunning(arguments: [String]) {
        for (target, running) in [(nil, Set<Int32>()), (Int32(99), Set([Int32(7)])), (nil, Set([Int32(1)]))] {
            let outcome = Self.run(arguments, target: target, running: running)
            #expect(outcome.sent.isEmpty, "\(arguments) target \(String(describing: target))")
            #expect(outcome.refusal?.status == 2, "\(arguments)")
            #expect(outcome.refusal?.message.contains("not running") == false, "\(arguments) \(outcome.refusal?.message ?? "")")
        }
    }

    @Test func anOversizedActivityIsStillAUsageErrorWhenNothingIsListening() {
        let outcome = Self.run(["activity", "start", "build", "--title", Self.oversizedTitle])
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.status == 2)
        #expect(outcome.refusal?.message.hasPrefix("payload: larger than 4096 bytes") == true)
    }

    @Test func activityErrorsKeepTheirWording() {
        #expect(Self.run(["activity"]).refusal?.message == "activity needs an action and an id\n\nUSAGE")
        #expect(Self.run(["activity", "start", "build", "extra", "--title", "Hi"]).refusal?.message == "unexpected argument 'extra'")
        #expect(Self.run(["nope"]).refusal?.message == "unknown command 'nope'\n\nUSAGE")
        #expect(Self.run(["timer", "0"]).refusal?.message == "timer needs a duration from 1s to 24h, such as 5m")
    }
}

@Suite("lilt process list")
struct LiltProcessTests {
    @Test func theExecutableNameIsTheAppAndNotTheCommand() {
        #expect(LiltProcesses.isLilt(executablePath: "/Applications/Lilt.app/Contents/MacOS/Lilt"))
        #expect(LiltProcesses.isLilt(executablePath: "/.build/debug/Lilt"))
        #expect(!LiltProcesses.isLilt(executablePath: "/Applications/Lilt.app/Contents/Helpers/lilt"))
        #expect(!LiltProcesses.isLilt(executablePath: "/.build/debug/LiltCLI"))
        #expect(!LiltProcesses.isLilt(executablePath: "/.build/debug/LiltMediaBridge"))
        #expect(!LiltProcesses.isLilt(executablePath: "/Applications/Lilt.app"))
        #expect(!LiltProcesses.isLilt(executablePath: ""))
    }

    @Test func thisProcessAndLaunchdAreNotLilt() throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = try #require(LiltProcesses.executablePath(pid))
        #expect(LiltProcesses.isLilt(pid) == LiltProcesses.isLilt(executablePath: path))
        #expect(!LiltProcesses.isLilt(pid))
        #expect(!LiltProcesses.isLilt(1))
        #expect(!LiltProcesses.isLilt(0))
        #expect(!LiltProcesses.isLilt(Int32.max))
        #expect(LiltProcesses.allIDs().contains(pid))
        #expect(LiltProcesses.running(matching: pid).isEmpty)
        #expect(LiltProcesses.running(matching: 1).isEmpty)
        #expect(!LiltProcesses.running(matching: nil).contains(pid))
        #expect(LiltAudience.resolve(target: pid, running: LiltProcesses.running(matching: pid)) == .absent(pid: pid))
    }
}
