import Foundation
import Testing
@testable import LiltCore

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// What `lilt` sends, and what it refuses, without a Lilt process. `lookup` is the seam:
/// the result passed in is what the command's process lookup established.
@Suite("lilt command receiver")
struct LiltCommandTests {
    private struct Outcome {
        var sent: [LiltCommand.Delivery] = []
        /// How many Lilts the request was sent to. Nil also when nobody knows.
        var listeners: Int?
        var report: LiltCommand.Report?
        var refusal: LiltCommand.Refusal?
    }

    private static func run(_ arguments: [String], target: Int32? = nil, lookup: LiltLookup = .known([]),
                            answer: CommandReply.Outcome? = nil) -> Outcome {
        run(arguments, target: target, answer: answer) { lookup }
    }

    private static func run(_ arguments: [String], target: Int32? = nil, answer: CommandReply.Outcome? = nil,
                            asking lookup: () -> LiltLookup) -> Outcome {
        let parsed = try! CommandLineOptions.parse(arguments)
        var outcome = Outcome()
        do {
            outcome.report = try LiltCommand.run(positional: parsed.positional, options: parsed.options, target: target,
                                                 lookup: lookup, now: now, usage: "USAGE") { delivery, listeners in
                outcome.sent.append(delivery)
                outcome.listeners = listeners
                return answer
            }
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
        /// Silence is a failure: the command is nothing without its answer, or no Lilt that
        /// stays silent knows it.
        var needsAnswer = false
        var testDescription: String { name }
    }

    private static let scripts: [Script] = [
        Script(name: "activity start", arguments: ["activity", "start", "build", "--title", "Building", "--symbol", "hammer.fill", "--progress", "0.2"]),
        Script(name: "activity update", arguments: ["activity", "update", "build", "--title", "Building", "--subtitle", "Linking", "--progress", "0.8"]),
        Script(name: "activity end", arguments: ["activity", "end", "build", "--client", "ci"]),
        Script(name: "timer", arguments: ["timer", "5m", "Tea"], object: "timer:300:Tea"),
        Script(name: "timer label", arguments: ["timer", "1h30m", "Deep", "work"], object: "timer:5400:Deep work"),
        Script(name: "timer list", arguments: ["timer", "list"], object: "timers", needsAnswer: true),
        Script(name: "timer list json", arguments: ["timer", "list", "--json"], object: "timers", needsAnswer: true),
        Script(name: "timer cancel", arguments: ["timer", "cancel", "timer.2"], object: "cancel-timer:timer.2", needsAnswer: true),
        Script(name: "open", arguments: ["open"], object: "expand"),
        Script(name: "expand", arguments: ["expand"], object: "expand"),
        Script(name: "close", arguments: ["close"], object: "collapse"),
        Script(name: "collapse", arguments: ["collapse"], object: "collapse"),
        Script(name: "toggle", arguments: ["toggle"], object: "toggle"),
        Script(name: "capture-hide on", arguments: ["capture-hide", "on"], object: "capture-hide:on"),
        Script(name: "capture-hide private", arguments: ["capture-hide", "private"], object: "capture-hide:private"),
        Script(name: "capture-hide off", arguments: ["capture-hide", "off"], object: "capture-hide:off"),
        Script(name: "settings", arguments: ["settings"], object: "settings"),
        Script(name: "state", arguments: ["state"], object: "state", needsAnswer: true),
    ]

    @Test(arguments: [[], ["unknown"], ["private", "off"]])
    func captureHidingRequiresOneKnownChoice(_ arguments: [String]) {
        let outcome = Self.run(["capture-hide"] + arguments, lookup: .known([8]))
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.status == LiltCommand.usageStatus)
    }

    @Test func theTwoFailuresUseDifferentStatuses() {
        #expect(LiltCommand.usageStatus == 2)
        #expect(LiltCommand.failureStatus == 1)
    }

    @Test func theAudienceNamesThePidItWasAskedAbout() {
        #expect(LiltAudience.resolve(target: nil, lookup: .known([])) == .absent(pid: nil))
        #expect(LiltAudience.resolve(target: nil, lookup: .known([4, 9])) == .running([4, 9]))
        #expect(LiltAudience.resolve(target: 4, lookup: .known([4, 9])) == .running([4]))
        #expect(LiltAudience.resolve(target: 3, lookup: .known([4, 9])) == .absent(pid: 3))
        #expect(LiltAudience.resolve(target: 3, lookup: .known([])) == .absent(pid: 3))
        #expect(LiltAudience.resolve(target: nil, lookup: .unknown) == .unknown)
        #expect(LiltAudience.resolve(target: 3, lookup: .unknown) == .unknown)
        #expect(LiltAudience.absent(pid: nil).refusal == Self.absent)
        #expect(LiltAudience.absent(pid: 4242).refusal == Self.absent(pid: 4242))
        #expect(LiltAudience.running([4]).refusal == nil)
        #expect(LiltAudience.unknown.refusal == nil)
    }

    // MARK: Nothing is listening

    @Test(arguments: scripts)
    func noLiltRefusesEverySendingCommand(script: Script) {
        let outcome = Self.run(script.arguments)
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent, status: LiltCommand.failureStatus))
    }

    @Test(arguments: scripts)
    func aNamedPidThatIsNotALiltRefusesEverySendingCommand(script: Script) {
        let outcome = Self.run(script.arguments, target: 4242, lookup: .known([7]))
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent(pid: 4242), status: LiltCommand.failureStatus))
    }

    @Test(arguments: scripts)
    func aMissingNamedPidRefusesTheSameWay(script: Script) {
        let outcome = Self.run(script.arguments, target: 2147483646, lookup: .known([]))
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.message == Self.absent(pid: 2147483646))
        #expect(outcome.refusal?.status == 1)
    }

    /// A failed lookup is not proof that Lilt is absent, so the request goes out and nothing is refused.
    @Test(arguments: scripts)
    func anUnknownLookupSendsEveryCommand(script: Script) throws {
        let found = Self.run(script.arguments, lookup: .known([8]), answer: .accepted())
        let unknown = Self.run(script.arguments, lookup: .unknown, answer: .accepted())
        let named = Self.run(script.arguments, target: 4242, lookup: .unknown, answer: .accepted())
        let delivery = try #require(found.sent.first)
        #expect(unknown.refusal == nil)
        #expect(unknown.sent == [delivery])
        #expect(named.refusal == nil)
        #expect(named.sent == [delivery])
    }

    // MARK: A Lilt is listening

    @Test(arguments: scripts)
    func aRunningLiltIsSentTheSameRequest(script: Script) throws {
        let broadcast = Self.run(script.arguments, lookup: .known([8, 9]), answer: .accepted())
        let addressed = Self.run(script.arguments, target: 8, lookup: .known([8, 9]))
        let delivery = try #require(broadcast.sent.first)
        #expect(broadcast.refusal == nil)
        #expect(broadcast.sent.count == 1)
        #expect(addressed.sent == [delivery])
        #expect(delivery.object == script.object)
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

    // MARK: Lilt answers

    @Test(arguments: scripts)
    func aRefusalFailsWithItsReason(script: Script) {
        let outcome = Self.run(script.arguments, lookup: .known([8]), answer: .refused(reason: "not now"))
        #expect(outcome.report == nil)
        #expect(outcome.refusal == LiltCommand.Refusal(message: "not now", status: 1))
    }

    @Test func aWarningIsReportedAndTheCommandWorked() {
        let outcome = Self.run(["open"], lookup: .known([8]), answer: .accepted(warning: "look here"))
        #expect(outcome.refusal == nil)
        #expect(outcome.report?.warning == "look here")
    }

    /// A Lilt from before replies never answers. Its commands keep working.
    @Test(arguments: scripts)
    func silenceFailsOnlyACommandThatNeedsTheAnswer(script: Script) {
        let outcome = Self.run(script.arguments, lookup: .known([8]), answer: nil)
        #expect(outcome.refusal?.status == (script.needsAnswer ? 1 : nil))
        #expect((outcome.refusal?.message.contains("did not answer") == true) == script.needsAnswer)
    }

    @Test func theStateIsPrintedAsItCame() {
        let outcome = Self.run(["state"], lookup: .known([8]), answer: .state("{\n  \"pid\" : 8\n}"))
        #expect(outcome.report == LiltCommand.Report(output: "{\n  \"pid\" : 8\n}"))
    }

    private static let running: [CommandReply.Timer] = [
        .init(id: "timer.2", label: "Focus", remainingSeconds: 1471, state: .running),
        .init(id: "timer.9", label: "Roast\tthe\nduck\u{1B}[2J", remainingSeconds: 5025, state: .paused),
        .init(id: "timer.10", label: "Tea", remainingSeconds: 0, state: .finished),
    ]

    @Test func timersAreListedOneToALine() {
        let outcome = Self.run(["timer", "list"], lookup: .known([8]), answer: .timers(Self.running))
        // A label keeps to its line and cannot drive the terminal.
        #expect(outcome.report?.output == """
            timer.2     24:31  running   Focus
            timer.9   1:23:45  paused    Roast the duck [2J
            timer.10     0:00  finished  Tea
            """)
        #expect(outcome.report?.warning == nil)
    }

    /// Any program of the user can post a list. Lilt's own ids are "timer.1", "timer.2" and so on.
    private static let madeUp: [CommandReply.Timer] = [
        .init(id: "timer.1", label: "Tea", remainingSeconds: 90, state: .running),
        .init(id: String(repeating: "x", count: 100_000), label: "Long", remainingSeconds: -5, state: .running),
        .init(id: "a\u{1B}[2J\u{9B}2J\nb", label: "e" + String(repeating: "\u{301}", count: 100_000), remainingSeconds: .min, state: .paused),
        .init(id: "e\u{301}", label: "Combined", remainingSeconds: .max, state: .paused),
    ]

    @Test func aMadeUpListKeepsTheTableInShape() throws {
        let output = try #require(Self.run(["timer", "list"], lookup: .known([8]), answer: .timers(Self.madeUp)).report?.output)
        let lines = output.components(separatedBy: "\n")
        let long = "2562047788015215:30:07"
        #expect(lines.count == 4)
        #expect(lines[0] == "timer.1                   " + String(repeating: " ", count: long.count - 4) + "1:30  running   Tea")
        #expect(lines[1] == String(repeating: "x", count: 23) + "…  " + String(repeating: " ", count: long.count - 4) + "0:00  running   Long")
        #expect(lines[2].hasPrefix("a [2J 2J b                " + String(repeating: " ", count: long.count - 4) + "0:00  paused    "))
        #expect(lines[2].unicodeScalars.count < 1100)
        #expect(lines[3] == "e\u{301}" + String(repeating: " ", count: 25) + long + "  paused    Combined")
        #expect(!lines.joined().unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
    }

    /// Lilt takes names of 40 characters, and one character may be many scalars.
    @Test func theLongestNameLiltTakesIsListedWhole() {
        let name = String(repeating: "\u{0928}\u{093F}", count: TimerLedger.maximumNameLength)
        let timer = CommandReply.Timer(id: "timer.12345678", label: name, remainingSeconds: 86_400, state: .finished)
        #expect(Self.run(["timer", "list"], lookup: .known([8]), answer: .timers([timer])).report?.output
            == "timer.12345678  24:00:00  finished  \(name)")
    }

    @Test func aMadeUpListIsJSONWithItsRealValues() throws {
        let output = try #require(Self.run(["timer", "list", "--json"], lookup: .known([8]), answer: .timers(Self.madeUp)).report?.output)
        #expect(try JSONDecoder().decode([CommandReply.Timer].self, from: Data(output.utf8)) == Self.madeUp)
    }

    @Test func timersAreListedAsJSON() throws {
        let outcome = Self.run(["timer", "list", "--json"], lookup: .known([8]), answer: .timers(Self.running))
        let output = try #require(outcome.report?.output)
        let list = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]])
        #expect(list.count == 3)
        #expect(list[0]["id"] as? String == "timer.2")
        #expect(list[0]["label"] as? String == "Focus")
        #expect(list[0]["remainingSeconds"] as? Int == 1471)
        #expect(list.map { $0["state"] as? String } == ["running", "paused", "finished"])
        #expect(list[1]["label"] as? String == "Roast\tthe\nduck\u{1B}[2J")
    }

    /// Nothing on stdout, so a script that counts lines counts none.
    @Test func noTimersIsNotAFailure() throws {
        let text = Self.run(["timer", "list"], lookup: .known([8]), answer: .timers([]))
        #expect(text.refusal == nil)
        #expect(text.report == LiltCommand.Report())
        let json = Self.run(["timer", "list", "--json"], lookup: .known([8]), answer: .timers([]))
        let output = try #require(json.report?.output)
        #expect(try JSONDecoder().decode([CommandReply.Timer].self, from: Data(output.utf8)).isEmpty)
    }

    @Test func everyLiltTheRequestGoesToIsWaitedFor() {
        #expect(Self.run(["open"], lookup: .known([8, 9])).listeners == 2)
        #expect(Self.run(["open"], target: 8, lookup: .known([8, 9])).listeners == 1)
        let unknown = Self.run(["open"], lookup: .unknown)
        #expect(unknown.sent.count == 1)
        #expect(unknown.listeners == nil)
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
        ["timer", "list", "extra"],
        ["timer", "cancel"],
        ["timer", "cancel", "timer.1", "timer.2"],
        ["timer", "cancel", ""],
        ["timer", "cancel", " \t"],
        ["nope"],
    ])
    func aWrongCommandIsAUsageErrorEvenWhenNoLiltIsRunning(arguments: [String]) {
        let situations: [(Int32?, LiltLookup)] = [
            (nil, .known([])),
            (99, .known([7])),
            (nil, .known([1])),
            (nil, .unknown),
            (99, .unknown),
        ]
        for (target, lookup) in situations {
            let outcome = Self.run(arguments, target: target, lookup: lookup)
            #expect(outcome.sent.isEmpty, "\(arguments) target \(String(describing: target))")
            #expect(outcome.refusal?.status == 2, "\(arguments)")
            #expect(outcome.refusal?.message.contains("not running") == false, "\(arguments) \(outcome.refusal?.message ?? "")")
        }
    }

    @Test func aWrongCommandDoesNotAskTheLookup() {
        var asked = false
        let outcome = Self.run(["nope"]) { asked = true; return .unknown }
        #expect(asked == false)
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.status == 2)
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
        #expect(!LiltProcesses.isLilt(executablePath: path))
        let ids = try #require(LiltProcesses.allIDs())
        #expect(ids.contains(pid))
        #expect(LiltProcesses.lookup(matching: pid) == .known([]))
        // pid 1's path can be unreadable. That answer is "cannot tell", not an empty find.
        let launchd = LiltProcesses.lookup(matching: 1)
        #expect(launchd == .known([]) || launchd == .unknown)
        #expect(LiltProcesses.lookup(matching: 2147483646) == .known([]))
        if case .known(let running) = LiltProcesses.lookup(matching: nil) {
            #expect(!running.contains(pid))
        }
        #expect(LiltAudience.resolve(target: pid, lookup: LiltProcesses.lookup(matching: pid)) == .absent(pid: pid))
    }

    @Test func onlyAMissingProcessIsConfirmedGone() {
        #expect(LiltProcesses.readFailure(ESRCH) == .gone)
        #expect(LiltProcesses.readFailure(EPERM) == .unread)
        #expect(LiltProcesses.readFailure(EACCES) == .unread)
        #expect(LiltProcesses.readFailure(0) == .unread)
        #expect(LiltProcesses.readExecutable(2147483646) == .gone)
        #expect(LiltProcesses.readExecutable(0) == .gone)
    }

    @Test func aFailedLookupIsNotAnEmptyAudience() {
        let lilt = "/Applications/Lilt.app/Contents/MacOS/Lilt"
        let other = "/bin/sleep"
        let exec: (Int32) -> LiltProcesses.ExecutableRead = { pid in
            switch pid {
            case 4: return .path(lilt)
            case 5: return .unread
            case 6: return .path(other)
            case 8: return .name("Lilt")
            case 9: return .name("stranger")
            default: return .gone
            }
        }
        #expect(LiltProcesses.lookup(target: nil, list: .unavailable, executable: { _ in .unread }) == .unknown)
        #expect(LiltProcesses.lookup(target: nil, list: .ids([5, 6]), executable: exec) == .unknown)
        #expect(LiltProcesses.lookup(target: nil, list: .ids([6]), executable: exec) == .known([]))
        #expect(LiltProcesses.lookup(target: nil, list: .ids([]), executable: { _ in .unread }) == .known([]))
        // A Lilt was found, and the one that cannot be read may be a second.
        #expect(LiltProcesses.lookup(target: nil, list: .ids([4, 5]), executable: exec) == .unknown)
        #expect(LiltProcesses.lookup(target: 4, list: .unavailable, executable: exec) == .known([4]))
        #expect(LiltProcesses.lookup(target: 5, list: .ids([4]), executable: exec) == .unknown)
        #expect(LiltProcesses.lookup(target: 6, list: .unavailable, executable: exec) == .known([]))
        #expect(LiltProcesses.lookup(target: 7, list: .unavailable, executable: exec) == .known([]))
        // A name stands in for a path that is gone.
        #expect(LiltProcesses.lookup(target: nil, list: .ids([6, 9]), executable: exec) == .known([]))
        #expect(LiltProcesses.lookup(target: nil, list: .ids([6, 8, 9]), executable: exec) == .known([8]))
        #expect(LiltProcesses.lookup(target: 9, list: .unavailable, executable: exec) == .known([]))

        var asked: [Int32] = []
        let ignored = LiltProcesses.lookup(target: nil, list: .unavailable) { pid in
            asked.append(pid)
            return .unread
        }
        #expect(ignored == .unknown)
        #expect(asked.isEmpty)
    }

    @Test func aNamedPidDoesNotListProcesses() {
        let lilt = "/Applications/Lilt.app/Contents/MacOS/Lilt"
        var listed = false
        let found = LiltProcesses.lookup(matching: 4, list: {
            listed = true
            return .ids([1, 4, 9])
        }, executable: { $0 == 4 ? .path(lilt) : .gone })
        #expect(found == .known([4]))
        #expect(!listed)

        listed = false
        let hidden = LiltProcesses.lookup(matching: 5, list: {
            listed = true
            return .ids([5])
        }, executable: { _ in .unread })
        #expect(hidden == .unknown)
        #expect(!listed)

        listed = false
        let broadcast = LiltProcesses.lookup(matching: nil, list: {
            listed = true
            return .ids([4])
        }, executable: { $0 == 4 ? .path(lilt) : .gone })
        #expect(broadcast == .known([4]))
        #expect(listed)
    }

    /// The positive path has to see a real process, not only a set handed to the decision.
    @Test func aLiveExecutableNamedLiltIsFoundAndThenStopped() throws {
        try StandInProcess.run(named: LiltProcesses.executableName) { process in
            let pid = process.processIdentifier
            #expect(LiltProcesses.lookup(matching: pid) == .known([pid]))
            guard case .known(let running) = LiltProcesses.lookup(matching: nil) else {
                Issue.record("listing processes could not tell while a Lilt-named executable was running")
                return
            }
            #expect(running.contains(pid))

            process.terminate()
            process.waitUntilExit()
            #expect(LiltProcesses.lookup(matching: pid) == .known([]))
        }
    }

    /// An app that updated itself while running has no readable executable path. It is still
    /// known not to be Lilt, so it cannot hide that no Lilt is running.
    @Test func aStrangerWhoseFileIsGoneIsKnownNotToBeLilt() throws {
        try StandInProcess.run(named: "stranger", unlinked: true) { process in
            #expect(LiltProcesses.lookup(matching: process.processIdentifier) == .known([]))
            #expect(LiltProcesses.lookup(matching: nil) != .unknown)
        }
    }

    /// The same happens to Lilt when its app is replaced under it. It still answers commands.
    @Test func aLiltWhoseFileIsGoneIsStillFound() throws {
        try StandInProcess.run(named: LiltProcesses.executableName, unlinked: true) { process in
            let pid = process.processIdentifier
            #expect(LiltProcesses.lookup(matching: pid) == .known([pid]))
            guard case .known(let running) = LiltProcesses.lookup(matching: nil) else {
                Issue.record("listing processes could not tell")
                return
            }
            #expect(running.contains(pid))
        }
    }

    /// Notifications stay within one user, so another user's processes say nothing about
    /// whether a command can be delivered.
    @Test func onlyThisUsersProcessesAreListed() throws {
        let ids = try #require(LiltProcesses.allIDs())
        #expect(ids.contains(ProcessInfo.processInfo.processIdentifier))
        #expect(!ids.contains(1))
    }
}
