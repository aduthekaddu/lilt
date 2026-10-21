import Foundation
import Testing
@testable import LiltCore

// The `lilt` executable run as a child process. `ActivityCommandTests` covers what the command
// decides and what it posts, in this process. What only the executable shows is its exit code
// and what reaches stderr, so that is all these tests look at. No test here reads a
// notification: they could only conclude "nothing posted" by waiting, which a slow machine
// turns into a flake, and the in-process seam says the same thing without waiting.

/// A child process with a deadline. Output goes to files, so no amount of it can fill a pipe
/// and block the child; the deadline ends a child that never exits.
private enum BoundedProcess {
    struct Output {
        var status: Int32
        var standardOutput: Data
        var standardError: Data
        var errorText: String { String(decoding: standardError, as: UTF8.self) }
    }

    /// The child outlived its deadline. It has been terminated and reaped by the time this is thrown.
    struct DidNotFinish: Error, CustomStringConvertible {
        var name: String
        var processID: Int32
        var timeout: TimeInterval
        var description: String {
            "\(name) (pid \(processID)) did not exit within \(timeout) s, so the test terminated it"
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
            // Only this child: by its own handle and its own process id.
            process.terminate()
            if exited.wait(timeout: .now() + grace) == .timedOut {
                kill(processID, SIGKILL)
                _ = exited.wait(timeout: .now() + grace)
            }
            throw DidNotFinish(name: executable.lastPathComponent, processID: processID, timeout: timeout)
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
            #expect(!BoundedProcess.exists(error.processID))
        } catch {
            Issue.record("unexpected error \(error)")
        }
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
    /// Larger than any process id macOS hands out, so a Lilt running on this Mac ignores every
    /// command these tests send, whatever happens to them.
    private static let unusedProcessID = "2147483646"
    private static let deadline: TimeInterval = 10

    private final class BundleLocator {}

    /// The `LiltCLI` product, which the build puts next to the test bundle; nil when it was not built.
    static let command: URL? = {
        let url = Bundle(for: BundleLocator.self).bundleURL.deletingLastPathComponent().appendingPathComponent("LiltCLI")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }()

    /// Runs `lilt` with `arguments`, with `LILT_PID` removed from the environment.
    private static func run(_ arguments: [String]) throws -> BoundedProcess.Output {
        let command = try #require(command, "the lilt command is not built next to the tests")
        var environment = ProcessInfo.processInfo.environment
        environment[CommandAddress.environmentVariable] = nil
        return try BoundedProcess.run(command, ["--pid", unusedProcessID] + arguments, environment: environment, timeout: deadline)
    }

    @Test(.enabled(if: CommandBoundaryTests.command != nil, "the lilt command is not built next to the tests"),
          arguments: ["start", "update"])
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
