import Foundation
import Testing
@testable import LiltCore

/// `lilt ask` and `lilt run` as real child processes. A stand-in process has the name the command
/// looks for, and this process answers what is addressed to it, so a real Lilt on this Mac ignores
/// every request.
@Suite("lilt ask and lilt run as processes", .serialized, .timeLimit(.minutes(2)))
struct AskAndRunBoundaryTests {
    private struct Heard {
        var name: String
        var payload: String
        var reply: String
        /// The stand-in's.
        var pid: Int32

        func answer(_ outcome: CommandReply.Outcome, to id: String? = nil) {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name(CommandReply.notificationName), object: id ?? reply,
                userInfo: try? CommandReply(outcome).userInfo(), deliverImmediately: true)
        }
    }

    /// Runs `body` with the pid of a stand-in Lilt that does `answer` with each request.
    private static func withLilt(_ answer: @escaping (Heard) -> Void, _ body: (Process) throws -> Void) throws {
        try StandInProcess.run(named: LiltProcesses.executableName) { lilt in
            let pid = lilt.processIdentifier
            let center = DistributedNotificationCenter.default()
            let observers = [QuestionRequest.notificationName, ExternalActivityRequest.notificationName].map { name in
                center.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { note in
                    guard note.userInfo?[CommandAddress.key] != nil, CommandAddress.isFor(pid, userInfo: note.userInfo),
                          let reply = CommandReply.requestID(in: note.userInfo),
                          let payload = note.userInfo?[ExternalActivityRequest.payloadKey] as? String else { return }
                    answer(Heard(name: name, payload: payload, reply: reply, pid: pid))
                }
            }
            defer { observers.forEach(center.removeObserver) }
            try body(lilt)
        }
    }

    // MARK: ask

    private static func ask(_ options: [String] = [], _ answer: @escaping (Heard) -> Void) throws -> BoundedProcess.Output {
        var output: BoundedProcess.Output?
        try withLilt(answer) { lilt in
            output = try CommandBoundaryTests.run(["ask", "Deploy?", "--button", "Yes", "--button", "No"] + options, pid: String(lilt.processIdentifier))
        }
        return try #require(output)
    }

    @Test(arguments: [(0, "Yes\n", Int32(0)), (1, "No\n", 1)])
    func thePressedButtonIsPrintedAndItsPlaceIsTheStatus(index: Int, label: String, status: Int32) throws {
        let output = try Self.ask { heard in
            heard.answer(.asking(process: heard.pid))
            heard.answer(.pressed(index))
        }
        #expect(output.status == status)
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == label)
        #expect(output.standardError.isEmpty)
    }

    /// Any program of the user can post an answer, and other questions have theirs.
    @Test func anAnswerToAnotherQuestionIsNotTaken() throws {
        let output = try Self.ask { heard in
            heard.answer(.asking(process: heard.pid))
            heard.answer(.pressed(0), to: UUID().uuidString)
            heard.answer(.pressed(7))
            heard.answer(.pressed(1))
        }
        #expect(output.status == 1)
        #expect(String(decoding: output.standardOutput, as: UTF8.self) == "No\n")
    }

    @Test func withoutAnAnswerTheStatusIsThreeAndNothingIsPrinted() throws {
        let ways: [(options: [String], says: String, (Heard) -> Void)] = [
            ([], "closed without an answer", { $0.answer(.asking(process: $0.pid)); $0.answer(.dismissed) }),
            (["--timeout", "1s"], "no answer within 1s", { $0.answer(.asking(process: $0.pid)) }),
            ([], "the island is full", { $0.answer(.refused(reason: "the island is full")) }),
            // As every Lilt before this one.
            ([], "Lilt did not answer", { _ in }),
        ]
        for (options, says, answer) in ways {
            let output = try Self.ask(options, answer)
            #expect(output.status == 3)
            #expect(output.standardOutput.isEmpty)
            #expect(output.errorText.contains(says))
            #expect(output.errorText.split(separator: "\n").count == 1)
        }
    }

    @Test func aLiltThatQuitsEndsTheWait() throws {
        try Self.withLilt({ heard in
            heard.answer(.asking(process: heard.pid))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { kill(heard.pid, SIGKILL) }
        }) { lilt in
            let output = try CommandBoundaryTests.run(["ask", "Deploy?"], pid: String(lilt.processIdentifier))
            #expect(output.status == 3)
            #expect(output.standardOutput.isEmpty)
            #expect(output.errorText == "lilt: Lilt quit before the question was answered\n")
        }
    }

    // MARK: run

    private static let absent = "2147483646"
    private static let warning = "lilt: warning: Lilt is not running, so it does not show this command\n"

    @Test(arguments: [Int32(0), 3, 255])
    func itEndsWithTheCommandsStatus(status: Int32) throws {
        let output = try CommandBoundaryTests.run(["run", "--", "/bin/sh", "-c", "exit \(status)"], pid: Self.absent)
        #expect(output.status == status)
        #expect(output.standardOutput.isEmpty)
        // One warning, and the command ran all the same.
        #expect(output.errorText == Self.warning)
    }

    @Test func aCommandThatCannotStartHasTheStatusesOfAShell() throws {
        let missing = try CommandBoundaryTests.run(["run", "--", "no-such-command-anywhere"], pid: Self.absent)
        #expect(missing.status == 127)
        #expect(missing.errorText == Self.warning + "lilt: no-such-command-anywhere: command not found\n")
        for path in ["/", "/etc/hosts"] {
            #expect(try CommandBoundaryTests.run(["run", "--", path], pid: Self.absent).status == 126)
        }
    }

    /// Through a shell, which is who sees 128 + n, and with a pipe on every stream.
    @Test func theStreamsTheArgumentsAndASignalPassThrough() throws {
        func shell(_ script: String) throws -> BoundedProcess.Output {
            try BoundedProcess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", script, "sh", CommandBoundaryTests.commandURL.path],
                                   environment: ["LILT_PID": Self.absent, "PATH": "/usr/bin:/bin"], timeout: 10)
        }
        let text = { (data: Data) in String(decoding: data, as: UTF8.self) }
        #expect(try shell(#""$1" run -- /bin/sh -c 'kill -TERM $$' 2>/dev/null; echo $?"#).standardOutput == Data("143\n".utf8))
        #expect(try text(shell(#"printf 'one\ntwo' | "$1" run -- cat 2>/dev/null"#).standardOutput) == "one\ntwo")
        #expect(try text(shell(#""$1" run -- sh -c 'echo out; echo err >&2' 2>&1 >/dev/null"#).standardOutput) == Self.warning + "err\n")
        // No shell reads them again, and bytes that are not text stay as they are.
        let output = try shell(#""$1" run -- printf '[%s]' 'a  b' '$HOME;' '*' --title -- '' "$(printf '\377')" 2>/dev/null"#)
        #expect(output.standardOutput == Data("[a  b][$HOME;][*][--title][--][][".utf8) + Data([0xff]) + Data("]".utf8))
        // It leaves no files of its own open in the command.
        let files = #"-c 'echo /dev/fd/*'"#
        #expect(try shell("\"$1\" run -- /bin/sh \(files) 2>/dev/null").standardOutput == shell("/bin/sh \(files) 2>/dev/null").standardOutput)
    }

    /// What Lilt is told to watch is the command itself, so a signal to `lilt run` is one to it.
    @Test func liltIsToldTheProcessOfTheCommand() throws {
        var requests: [ExternalActivityRequest] = []
        var output: BoundedProcess.Output?
        try Self.withLilt({ heard in
            if let request = try? ExternalActivityRequest.decode(heard.payload) { requests.append(request) }
            heard.answer(.accepted())
        }) { lilt in
            output = try CommandBoundaryTests.run(["run", "--title", "Tests", "--", "/bin/sh", "-c", "echo $$"], pid: String(lilt.processIdentifier))
            // Talking to Lilt first leaves no open file and no blocked signal behind.
            let inherited = ["-c", "echo /dev/fd/*; ps -o sigmask= -p $$"]
            #expect(try CommandBoundaryTests.run(["run", "--", "/bin/sh"] + inherited, pid: String(lilt.processIdentifier)).standardOutput
                == BoundedProcess.run(URL(fileURLWithPath: "/bin/sh"), inherited, timeout: 10).standardOutput)
            requests.removeLast()
        }
        #expect(requests.count == 1)
        #expect(requests.first?.action == .run)
        #expect(requests.first?.title == "Tests")
        #expect(output?.status == 0)
        #expect(output?.standardError.isEmpty == true)
        #expect(requests.first?.process.map { "\($0)\n" } == String(decoding: output?.standardOutput ?? Data(), as: UTF8.self))
    }

    /// A Lilt that hangs costs the command a quarter of a second, once.
    @Test func aLiltThatDoesNotAnswerHardlyDelaysTheCommand() throws {
        try Self.withLilt({ _ in }) { lilt in
            let start = ContinuousClock.now
            let output = try CommandBoundaryTests.run(["run", "--", "/bin/sh", "-c", "exit 4"], pid: String(lilt.processIdentifier))
            #expect(output.status == 4)
            #expect(output.standardError.isEmpty)
            #expect(ContinuousClock.now - start < .seconds(2))
        }
    }
}
