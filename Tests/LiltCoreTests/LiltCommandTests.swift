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
        var refusal: LiltCommand.Refusal?
    }

    private static func run(_ arguments: [String], target: Int32? = nil, lookup: LiltLookup = .known([])) -> Outcome {
        let parsed = try! CommandLineOptions.parse(arguments)
        var outcome = Outcome()
        do {
            try LiltCommand.run(positional: parsed.positional, options: parsed.options, target: target, lookup: { lookup },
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
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent, status: LiltCommand.notRunningStatus))
    }

    @Test(arguments: scripts)
    func aNamedPidThatIsNotALiltRefusesEverySendingCommand(script: Script) {
        let outcome = Self.run(script.arguments, target: 4242, lookup: .known([7]))
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal == LiltCommand.Refusal(message: Self.absent(pid: 4242), status: LiltCommand.notRunningStatus))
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
        let found = Self.run(script.arguments, lookup: .known([8]))
        let unknown = Self.run(script.arguments, lookup: .unknown)
        let named = Self.run(script.arguments, target: 4242, lookup: .unknown)
        let delivery = try #require(found.sent.first)
        #expect(unknown.refusal == nil)
        #expect(unknown.sent == [delivery])
        #expect(named.refusal == nil)
        #expect(named.sent == [delivery])
    }

    // MARK: A Lilt is listening

    @Test(arguments: scripts)
    func aRunningLiltIsSentTheSameRequest(script: Script) throws {
        let broadcast = Self.run(script.arguments, lookup: .known([8, 9]))
        let addressed = Self.run(script.arguments, target: 8, lookup: .known([8, 9]))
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
        let outcome = Self.runAsking(["nope"]) { asked = true; return .unknown }
        #expect(asked == false)
        #expect(outcome.sent.isEmpty)
        #expect(outcome.refusal?.status == 2)
    }

    private static func runAsking(_ arguments: [String], lookup: @escaping () -> LiltLookup) -> Outcome {
        let parsed = try! CommandLineOptions.parse(arguments)
        var outcome = Outcome()
        do {
            try LiltCommand.run(positional: parsed.positional, options: parsed.options, target: nil, lookup: lookup,
                               now: now, usage: "USAGE") { outcome.sent.append($0) }
        } catch {
            outcome.refusal = error
        }
        return outcome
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
        #expect(LiltProcesses.lookup(target: nil, list: .ids([4, 5]), executable: exec) == .known([4]))
        #expect(LiltProcesses.lookup(target: 4, list: .unavailable, executable: exec) == .known([4]))
        #expect(LiltProcesses.lookup(target: 5, list: .ids([4]), executable: exec) == .unknown)
        #expect(LiltProcesses.lookup(target: 6, list: .unavailable, executable: exec) == .known([]))
        #expect(LiltProcesses.lookup(target: 7, list: .unavailable, executable: exec) == .known([]))
        // A name stands in for a path that is gone.
        #expect(LiltProcesses.lookup(target: nil, list: .ids([6, 9]), executable: exec) == .known([]))
        #expect(LiltProcesses.lookup(target: nil, list: .ids([5, 8, 9]), executable: exec) == .known([8]))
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

    /// A small program built under a temporary `name` and run. Its file is deleted while it runs
    /// when `unlinked`, as an update that replaces an app does. It is compiled here because macOS
    /// kills a copy of one of its own tools as soon as it starts.
    private static func withRunningProgram(named name: String, unlinked: Bool = false, _ body: (Process) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-named-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent(name)
        let source = root.appendingPathComponent("echo.c")
        try "#include <unistd.h>\nint main(void) { char c; while (read(0, &c, 1) == 1) write(1, &c, 1); return 0; }\n"
            .write(to: source, atomically: true, encoding: .utf8)
        let compiler = try Process.run(URL(fileURLWithPath: "/usr/bin/cc"), arguments: ["-o", executable.path, source.path])
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        // A process whose file goes before it has loaded dies. One that echoes has loaded.
        input.fileHandleForWriting.write(Data("!".utf8))
        try #require(output.fileHandleForReading.availableData == Data("!".utf8))
        if unlinked { try FileManager.default.removeItem(at: executable) }
        try body(process)
    }

    /// The positive path has to see a real process, not only a set handed to the decision.
    @Test func aLiveExecutableNamedLiltIsFoundAndThenStopped() throws {
        try Self.withRunningProgram(named: LiltProcesses.executableName) { process in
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
        try Self.withRunningProgram(named: "stranger", unlinked: true) { process in
            #expect(LiltProcesses.lookup(matching: process.processIdentifier) == .known([]))
            #expect(LiltProcesses.lookup(matching: nil) != .unknown)
        }
    }

    /// The same happens to Lilt when its app is replaced under it. It still answers commands.
    @Test func aLiltWhoseFileIsGoneIsStillFound() throws {
        try Self.withRunningProgram(named: LiltProcesses.executableName, unlinked: true) { process in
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
