import Foundation
import Testing
@testable import LiltCore

// The `lilt` executable run as a child process. `ActivityCommandTests` and `LiltCommandTests`
// cover what the command decides and what it posts, in this process. What only the executable
// shows is its exit code, what it prints, and that an answer reaches it. No test here waits to
// conclude that nothing was posted: a slow machine turns that into a flake, and the in-process
// seam says the same thing without waiting.

/// A child process with a deadline. Output goes to files, so no amount of it can fill a pipe
/// and block the child; the deadline ends a child that never exits.
enum BoundedProcess {
    struct Output {
        var status: Int32
        var standardOutput: Data
        var standardError: Data
        var errorText: String { String(decoding: standardError, as: UTF8.self) }
    }

    /// The child outlived its deadline. `cleanup` says whether the test saw it exit afterwards.
    struct DidNotFinish: Error, CustomStringConvertible {
        enum Cleanup: Equatable {
            /// It exited after SIGTERM.
            case terminated
            /// It outlasted SIGTERM and exited after SIGKILL.
            case killed
            /// It was not seen to exit in the time allowed after SIGKILL. `killFailure` is the
            /// `errno` of a SIGKILL that could not be sent, if that happened.
            case unconfirmed(killFailure: Int32?)
        }

        var name: String
        var processID: Int32
        var timeout: TimeInterval
        var grace: TimeInterval
        var cleanup: Cleanup

        var description: String {
            let start = "\(name) (pid \(processID)) did not exit within \(timeout) s"
            switch cleanup {
            case .terminated:
                return "\(start); the test terminated it (SIGTERM) and saw it exit"
            case .killed:
                return "\(start); it outlasted SIGTERM, so the test killed it (SIGKILL) and saw it exit"
            case .unconfirmed(let killFailure):
                let kill = killFailure.map { "SIGKILL could not be sent (errno \($0))" } ?? "SIGKILL was sent"
                return "\(start); the test sent SIGTERM, then SIGKILL, but did not see it exit within \(grace) s of each, "
                    + "so it may still be running (\(kill); cleanup is best-effort)"
            }
        }
    }

    /// `timeout` ends the wait for the child; `grace` is how long it then gets to die after
    /// SIGTERM, and after SIGKILL, before the test stops waiting for it.
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval, grace: TimeInterval = 2) throws -> Output {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-boundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        for url in [outputURL, errorURL] {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let outputFile = try FileHandle(forWritingTo: outputURL)
        let errorFile = try FileHandle(forWritingTo: errorURL)
        defer {
            try? outputFile.close()
            try? errorFile.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputFile
        process.standardError = errorFile
        // Foundation reaps the child before it calls this, so a signal here means "gone".
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let processID = process.processIdentifier

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            // Only this child: by its own handle and its own process id. Every wait is bounded;
            // what the error reports is what the test saw, not what it hoped for.
            var cleanup = DidNotFinish.Cleanup.terminated
            process.terminate()
            if exited.wait(timeout: .now() + grace) == .timedOut {
                let killFailure: Int32? = kill(processID, SIGKILL) == 0 ? nil : errno
                cleanup = exited.wait(timeout: .now() + grace) == .success ? .killed : .unconfirmed(killFailure: killFailure)
            }
            throw DidNotFinish(name: executable.lastPathComponent, processID: processID, timeout: timeout,
                               grace: grace, cleanup: cleanup)
        }
        return Output(status: process.terminationStatus,
                      standardOutput: try Data(contentsOf: outputURL), standardError: try Data(contentsOf: errorURL))
    }

    /// Whether a process with this id still exists (a reaped child does not).
    static func exists(_ processID: Int32) -> Bool {
        kill(processID, 0) == 0 || errno != ESRCH
    }
}

@Suite("lilt child process harness")
struct BoundedProcessTests {
    private static let shell = URL(fileURLWithPath: "/bin/sh")

    @Test func aChildThatNeverExitsIsTerminatedAndReaped() {
        do {
            _ = try BoundedProcess.run(URL(fileURLWithPath: "/bin/sleep"), ["60"], timeout: 0.3)
            Issue.record("a 60 second sleep finished within 0.3 seconds")
        } catch let error as BoundedProcess.DidNotFinish {
            #expect(error.cleanup == .terminated)
            #expect(error.description.contains("did not exit within"))
            #expect(!BoundedProcess.exists(error.processID))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func aChildThatIgnoresTerminateIsKilled() {
        // The shell ignores SIGTERM and keeps waiting on its sleep.
        do {
            _ = try BoundedProcess.run(Self.shell, ["-c", "trap '' TERM; while :; do sleep 1; done"],
                                    timeout: 0.3, grace: 0.3)
            Issue.record("a loop that never ends finished within 0.3 seconds")
        } catch let error as BoundedProcess.DidNotFinish {
            #expect(error.cleanup == .killed)
            #expect(error.description.contains("SIGKILL"))
            #expect(!BoundedProcess.exists(error.processID))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func theErrorSaysWhenCleanupWasNotConfirmed() {
        // The case a test cannot provoke on demand, so the wording is checked on its own.
        let error = BoundedProcess.DidNotFinish(name: "lilt", processID: 4242, timeout: 10, grace: 2,
                                                cleanup: .unconfirmed(killFailure: nil))
        #expect(error.description.contains("may still be running"))
        #expect(error.description.contains("best-effort"))
        #expect(!error.description.contains("saw it exit"))
        let failed = BoundedProcess.DidNotFinish(name: "lilt", processID: 4242, timeout: 10, grace: 2,
                                                 cleanup: .unconfirmed(killFailure: EPERM))
        #expect(failed.description.contains("SIGKILL could not be sent (errno \(EPERM))"))
    }

    @Test func plentyOfOutputOnBothStreamsDoesNotBlockTheChild() throws {
        // Sixteen times what a pipe holds, on each stream, written one after the other.
        let size = 1_048_576
        let output = try BoundedProcess.run(Self.shell, ["-c", "head -c \(size) /dev/zero; head -c \(size) /dev/zero >&2; exit 3"],
                                            timeout: 20)
        #expect(output.status == 3)
        #expect(output.standardOutput.count == size)
        #expect(output.standardError.count == size)
    }
}

@Suite("lilt command boundary")
struct CommandBoundaryTests {
    /// Larger than any process id macOS hands out. It is not a Lilt, so a command addressed to
    /// it is refused before anything is sent.
    private static let unusedProcessID = "2147483646"
    private static let deadline: TimeInterval = 10

    private final class BundleLocator {}

    /// Where the build puts the `LiltCLI` product: next to the test bundle. The test target
    /// depends on it, so it has to be there.
    static let commandURL = Bundle(for: BundleLocator.self).bundleURL
        .deletingLastPathComponent().appendingPathComponent("LiltCLI")

    /// The command was not where the build puts it. A failure, not a skip: without it the
    /// tests below would check nothing and still look green.
    private struct CommandMissing: Error, CustomStringConvertible {
        var path: String
        var description: String {
            "the lilt command is not built: looked for an executable at \(path), next to the test bundle. "
                + "The test target depends on LiltCLI, so a build of the tests should have produced it."
        }
    }

    /// Runs `lilt` with `arguments`. `pid` is passed as `--pid` when set. `environmentPID` is
    /// `LILT_PID` when set, and the variable is removed otherwise. `variables` go on top of this
    /// process's environment.
    static func run(_ arguments: [String], pid: String? = unusedProcessID, environmentPID: String? = nil,
                    variables: [String: String] = [:]) throws -> BoundedProcess.Output {
        guard FileManager.default.isExecutableFile(atPath: commandURL.path) else {
            throw CommandMissing(path: commandURL.path)
        }
        var environment = ProcessInfo.processInfo.environment
        environment[CommandAddress.environmentVariable] = environmentPID
        environment.merge(variables) { $1 }
        var commandArguments = arguments
        if let pid { commandArguments = ["--pid", pid] + arguments }
        return try BoundedProcess.run(commandURL, commandArguments, environment: environment, timeout: deadline)
    }

    private static let sending: [[String]] = [
        ["activity", "start", "build", "--title", "Building"],
        ["activity", "update", "build", "--title", "Building"],
        ["activity", "end", "build"],
        ["timer", "5m", "Tea"],
        ["timer", "list"],
        ["timer", "cancel", "timer.1"],
        ["open"],
        ["expand"],
        ["close"],
        ["collapse"],
        ["toggle"],
        ["settings"],
        ["state"],
    ]

    private static func absentLine(_ pid: String) -> String {
        "lilt: Lilt is not running at pid \(pid). Open Lilt, then try again.\n"
    }

    @Test(arguments: sending)
    func aCommandAddressedToSomethingOtherThanLiltExitsWithOne(arguments: [String]) throws {
        let output = try Self.run(arguments)
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText == Self.absentLine(Self.unusedProcessID))
    }

    @Test func anEnvironmentPidThatIsNotALiltExitsWithOne() throws {
        let output = try Self.run(["open"], pid: nil, environmentPID: Self.unusedProcessID)
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText == Self.absentLine(Self.unusedProcessID))
    }

    @Test func aLiveProcessThatIsNotLiltExitsWithOne() throws {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let output = try Self.run(["close"], pid: pid)
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText == Self.absentLine(pid))
    }

    @Test func aWrongCommandStillExitsWithTwoWhenNothingIsListening() throws {
        let missingTitle = try Self.run(["activity", "start", "build"])
        #expect(missingTitle.status == 2)
        #expect(missingTitle.errorText.contains("title"))
        #expect(!missingTitle.errorText.contains("not running"))

        let unknown = try Self.run(["dance"])
        #expect(unknown.status == 2)
        #expect(unknown.errorText.hasPrefix("lilt: unknown command 'dance'\n"))

        let option = try Self.run(["open", "--title", "x"])
        #expect(option.status == 2)
        #expect(option.errorText.hasPrefix("lilt: unknown option --title\n"))
    }

    @Test func aMalformedProcessVariableIsStillAUsageError() throws {
        let output = try Self.run(["open"], pid: nil, environmentPID: "nope")
        #expect(output.status == 2)
        #expect(output.errorText == "lilt: \(CommandAddress.environmentVariable) is not a process id\n")
    }

    @Test(arguments: ["--help", "-h", "help"])
    func helpExitsZero(arguments: String) throws {
        let output = try Self.run([arguments], pid: nil, environmentPID: "nope")
        #expect(output.status == 0)
        #expect(output.standardError.isEmpty)
        // The exit statuses a script relies on.
        let text = String(decoding: output.standardOutput, as: UTF8.self)
        #expect(text.contains("0   Lilt took the request"))
        #expect(text.contains("1   Lilt is not running, or it refused the request"))
        #expect(text.contains("2   the command is wrong"))
    }

    @Test(arguments: [["version", "extra"], ["version", "--bogus", "x"], ["--version", "--title", "x"], ["--version", "--version"],
                      ["version", "--version"], ["version", "--pid", "42"], ["--pid", "42", "--version"]])
    func aVersionRequestWithAnythingElseIsWrong(arguments: [String]) throws {
        let output = try Self.run(arguments, pid: nil)
        #expect(output.status == 2)
        #expect(output.standardOutput.isEmpty)
        // It is a command, only not with these.
        #expect(!output.errorText.contains("unknown command"))
    }

    /// `lilt` as it ships, inside an app, and as a link to it on the PATH.
    @Test(arguments: ["version", "--version"])
    func theVersionIsThatOfTheAppTheCommandShipsIn(argument: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-version-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Lilt.app/Contents")
        let command = contents.appendingPathComponent("Helpers/lilt")
        try FileManager.default.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.commandURL, to: command)
        let info = ["CFBundleShortVersionString": "3.2.1", "CFBundleVersion": "7"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let link = root.appendingPathComponent("lilt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: command)

        for executable in [command, link] {
            // A malformed LILT_PID shows that no Lilt is looked for.
            let output = try BoundedProcess.run(executable, [argument], environment: [CommandAddress.environmentVariable: "nope"],
                                                timeout: Self.deadline)
            #expect(output.status == 0)
            #expect(String(decoding: output.standardOutput, as: UTF8.self) == "lilt 3.2.1 (7)\n")
            #expect(output.standardError.isEmpty)
        }
        // Straight from the build folder there is no app around it.
        #expect(String(decoding: try Self.run([argument], pid: nil).standardOutput, as: UTF8.self) == "lilt dev\n")
    }

    /// Asking for the version does not hide a request that was not carried out.
    @Test func versionIsNotAnOptionOfOtherCommands() throws {
        let output = try Self.run(["open", "--version"])
        #expect(output.status == 2)
        #expect(output.errorText.hasPrefix("lilt: unknown option --version\n"))
    }

    @Test(arguments: ["start", "update"])
    func anOversizedActivityExitsWithTwoAndSaysWhyOnStderr(action: String) throws {
        let title = "a" + String(repeating: "\u{0301}", count: 5000)
        let output = try Self.run(["activity", action, "boundary-\(action)", "--title", title])

        #expect(output.status == 2)
        #expect(output.standardOutput.isEmpty)
        // One short line that says what is wrong, never the oversized title itself.
        let text = output.errorText
        #expect(text.hasPrefix("lilt: payload: larger than 4096 bytes"))
        #expect(text.hasSuffix("\n"))
        #expect(text.split(separator: "\n").count == 1)
        #expect(text.utf8.count < 200)
        #expect(!text.contains("\u{0301}"))
    }
}

/// The executable and an answering Lilt: a stand-in process carries the name the command looks
/// for, and this process answers what is addressed to it. Each request names the stand-in's pid,
/// so a real Lilt on this Mac ignores it.
@Suite("lilt command answers", .serialized)
struct CommandAnswerBoundaryTests {
    private static func run(_ arguments: [String], variables: [String: String] = [:],
                            answering outcomes: CommandReply.Outcome...) throws -> BoundedProcess.Output {
        try run(arguments, variables: variables) { _ in outcomes }
    }

    /// `answer` is given the pid it answers for.
    private static func run(_ arguments: [String], variables: [String: String] = [:],
                            answer: @escaping (Int32) -> [CommandReply.Outcome]) throws -> BoundedProcess.Output {
        var output: BoundedProcess.Output?
        try StandInProcess.run(named: LiltProcesses.executableName) { process in
            let pid = process.processIdentifier
            let center = DistributedNotificationCenter.default()
            let observers = ["dev.lilt.command", "dev.lilt.debug", ExternalActivityRequest.notificationName].map { name in
                center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { request in
                    guard request.userInfo?[CommandAddress.key] != nil, CommandAddress.isFor(pid, userInfo: request.userInfo),
                          let id = CommandReply.requestID(in: request.userInfo) else { return }
                    for outcome in answer(pid) {
                        DistributedNotificationCenter.default().postNotificationName(
                            Notification.Name(CommandReply.notificationName), object: id,
                            userInfo: try? CommandReply(outcome).userInfo(), deliverImmediately: true)
                    }
                }
            }
            defer { observers.forEach(center.removeObserver) }
            output = try CommandBoundaryTests.run(arguments, pid: String(pid), variables: variables)
        }
        return try #require(output)
    }

    @Test func aRefusalExitsWithOneAndItsReason() throws {
        let output = try Self.run(["timer", "cancel", "timer.9"], answering: .refused(reason: "there is no timer 'timer.9'"))
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText == "lilt: there is no timer 'timer.9'\n")
    }

    @Test func aWarningIsPrintedAndTheCommandStillExitsZero() throws {
        let output = try Self.run(["activity", "start", "build", "--title", "Building"], answering: .accepted(warning: "look here"))
        #expect(output.status == 0)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText == "lilt: warning: look here\n")
    }

    @Test func anAcceptedRequestSaysNothing() throws {
        let output = try Self.run(["open"], answering: .accepted())
        #expect(output.status == 0)
        #expect(output.standardOutput.isEmpty)
        #expect(output.standardError.isEmpty)
    }

    @Test func theTimersAreOnStandardOutput() throws {
        let timers = [CommandReply.Timer(id: "timer.1", label: "Tea", remainingSeconds: 90, state: .running)]
        let output = try Self.run(["timer", "list"], answering: .timers(timers))
        #expect(output.status == 0)
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == "timer.1  1:30  running   Tea\n")
        #expect(output.standardError.isEmpty)
    }

    /// Two calls in a row each get their own answer.
    @Test func theStateIsOnStandardOutputEveryTime() throws {
        for state in [#"{"pointer":"outside"}"#, #"{"pointer":"inside"}"#] {
            let output = try Self.run(["state"], answering: .state(state))
            #expect(output.status == 0)
            #expect(String(decoding: output.standardOutput, as: UTF8.self) == state + "\n")
            #expect(output.standardError.isEmpty)
        }
    }

    /// Lilt 1.0.0 writes its state to a file and never answers. Every Lilt writes the same file,
    /// so one written by another is not the answer.
    @Test(arguments: [0, 1])
    func aStateWrittenToTheFileCountsForTheLiltThatWasAsked(pidOffset: Int32) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/Caches/dev.lilt.Lilt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = try Self.run(["state"], variables: ["CFFIXED_USER_HOME": home.path]) { pid in
            try? Data("{\"pid\":\(pid + pidOffset)}".utf8).write(to: folder.appendingPathComponent("debug-state.json"))
            return []
        }
        let text = String(decoding: output.standardOutput, as: UTF8.self)
        #expect(output.status == (pidOffset == 0 ? 0 : 1))
        #expect(text.hasPrefix("{\"pid\":") == (pidOffset == 0))
    }

    @Test func aStateThatNeverComesSaysWhyInPlainWords() throws {
        let output = try Self.run(["state"])
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText.hasPrefix("lilt: Lilt did not answer."))
        #expect(output.errorText.contains("diagnostics"))
        #expect(!output.errorText.contains("defaults write"))
    }

    /// Lilt 1.0.0 has no list to give. Printing nothing would read as "no timers".
    @Test func aListThatNeverComesExitsWithOne() throws {
        let output = try Self.run(["timer", "list"])
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText.hasPrefix("lilt: Lilt did not answer."))
    }

    /// Lilt 1.0.0 does not answer. The command then does what it did before.
    @Test func aLiltThatNeverAnswersStillExitsZero() throws {
        let output = try Self.run(["open"])
        #expect(output.status == 0)
        #expect(output.standardOutput.isEmpty)
        #expect(output.standardError.isEmpty)
    }

    /// Printing nothing, as this answer would have it, reads as "no timers".
    @Test(arguments: [["timer", "list"], ["timer", "list", "--json"], ["state"]])
    func anAnswerOfAnotherKindIsNoAnswer(arguments: [String]) throws {
        let output = try Self.run(arguments, answering: .accepted())
        #expect(output.status == 1)
        #expect(output.standardOutput.isEmpty)
        #expect(output.errorText.hasPrefix("lilt: Lilt did not answer."))
    }

    @Test func theRightAnswerIsWaitedForAfterAnotherKind() throws {
        let list = try Self.run(["timer", "list"], answering: .accepted(), .pressed(0),
                                .timers([.init(id: "timer.1", label: "Tea", remainingSeconds: 90, state: .running)]))
        #expect(list.status == 0)
        #expect(String(decoding: list.standardOutput, as: UTF8.self) == "timer.1  1:30  running   Tea\n")
        let refused = try Self.run(["open"], answering: .state("{}"), .refused(reason: "not now"))
        #expect(refused.status == 1)
        #expect(refused.standardOutput.isEmpty)
        #expect(refused.errorText == "lilt: not now\n")
    }

    /// Emoji and some scripts join letters with an invisible character. The longest name that Lilt
    /// takes has 40 characters, here of 11 code points each.
    @Test(arguments: [String(repeating: "👨🏽\u{200D}👩🏽\u{200D}👧🏽\u{200D}👦🏽", count: 40), "می\u{200C}خواهم"])
    func aNameThatLiltTakesIsPrintedWhole(label: String) throws {
        let list = try Self.run(["timer", "list"], answering: .timers([.init(id: "timer.1", label: label, remainingSeconds: 90, state: .running)]))
        #expect(String(decoding: list.standardOutput, as: UTF8.self) == "timer.1  1:30  running   \(label)\n")
    }

    /// Any program of the user can post an answer.
    @Test func theWordsOfAnAnswerStayOnOneShortLine() throws {
        let words = "no\u{1B}[2J\u{9B}2J\n" + String(repeating: "e\u{301}", count: 5000)
        for (outcome, prefix) in [(CommandReply.Outcome.refused(reason: words), "lilt: no "), (.accepted(warning: words), "lilt: warning: no ")] {
            let text = try Self.run(["open"], answering: outcome).errorText
            #expect(text.hasPrefix(prefix))
            #expect(text.hasSuffix("\n"))
            #expect(!text.dropLast().unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
            #expect(text.utf8.count < 2000)
        }
    }

    /// The state keeps its lines, and nothing else that moves the terminal.
    @Test func aStateSendsTheTerminalNoControlCodes() throws {
        let output = try Self.run(["state"], answering: .state("{\n  \"a\" : \u{1B}[2J\u{9B}2J\r1\n}"))
        #expect(output.status == 0)
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == "{\n  \"a\" :  [2J 2J 1\n}\n")
    }

    /// The clock goes back an hour while the command waits. It still waits its one second, not an
    /// hour more: a run that does not end in time throws.
    @Test func settingTheClockBackDoesNotMakeTheWaitLonger() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-clock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = root.appendingPathComponent("clock.dylib")
        // Replaces both calls that read the clock, for the one process that loads it.
        try StandInProcess.compile("""
            #include <sys/time.h>
            #include <time.h>
            static unsigned long long loaded;
            __attribute__((constructor)) static void load(void) { loaded = clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
            static time_t back(void) {
                return loaded && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - loaded > 500000000 ? 3600 : 0;
            }
            static int day(struct timeval *now, void *zone) {
                int result = gettimeofday(now, zone);
                if (now) now->tv_sec -= back();
                return result;
            }
            static int get(clockid_t id, struct timespec *now) {
                int result = clock_gettime(id, now);
                if (id == CLOCK_REALTIME) now->tv_sec -= back();
                return result;
            }
            __attribute__((used, section("__DATA,__interpose"))) static const struct { const void *new, *old; } calls[] = {
                { (void *)day, (void *)gettimeofday }, { (void *)get, (void *)clock_gettime },
            };
            """, to: clock, options: ["-dynamiclib"])
        let output = try Self.run(["open"], variables: ["DYLD_INSERT_LIBRARIES": clock.path])
        #expect(output.status == 0)
        #expect(output.standardError.isEmpty)
    }
}
