import Foundation
import Testing
@testable import LiltCore

/// `lilt ask` as a real child process. A stand-in process has the name the command
/// looks for, and this process answers what is addressed to it, so a real Lilt on this Mac ignores
/// every request.
@Suite("lilt ask as a process", .serialized, .timeLimit(.minutes(2)))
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
}
