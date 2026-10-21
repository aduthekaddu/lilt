import Foundation
import Testing
@testable import LiltCore

/// The `lilt` executable itself, run as a child process: what a script sees when it sends an
/// activity that is too large. Nothing here launches Lilt.app; the command's own notifications
/// are observed in this process, and every run is addressed to a process id that no running
/// Lilt can have, so a Lilt on the same Mac would ignore them.
@Suite("lilt command boundary")
struct CommandBoundaryTests {
    /// Larger than the largest process id macOS hands out.
    private static let unusedProcessID = "2147483646"

    private final class BundleLocator {}

    /// The `LiltCLI` product, built next to the test bundle.
    private static func commandURL() throws -> URL {
        let bundle = Bundle(for: BundleLocator.self)
        let url = bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("LiltCLI")
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            throw CommandNotBuilt(path: url.path)
        }
        return url
    }

    private struct CommandNotBuilt: Error, CustomStringConvertible {
        let path: String
        var description: String { "the lilt command was not built at \(path)" }
    }

    private struct CommandResult {
        var status: Int32
        var standardError: String
    }

    /// Runs `lilt` with `arguments` and the environment of this process minus `LILT_PID`.
    private static func run(_ arguments: [String]) throws -> CommandResult {
        let process = Process()
        process.executableURL = try commandURL()
        process.arguments = ["--pid", unusedProcessID] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment[CommandAddress.environmentVariable] = nil
        process.environment = environment
        let standardError = Pipe()
        process.standardError = standardError
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // Both runs here write far less than a pipe holds, so reading after exit cannot block.
        process.waitUntilExit()
        let data = standardError.fileHandleForReading.readDataToEndOfFile()
        return CommandResult(status: process.terminationStatus, standardError: String(decoding: data, as: UTF8.self))
    }

    /// The payloads of activity notifications for one activity id, as this process hears them.
    private final class ActivityNotifications: @unchecked Sendable {
        private let lock = NSLock()
        private var payloads: [String] = []
        private var observer: NSObjectProtocol?
        private let queue = OperationQueue()

        init(activityID: String) {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(ExternalActivityRequest.notificationName), object: nil, queue: queue
            ) { [self] notification in
                guard let payload = notification.userInfo?[ExternalActivityRequest.payloadKey] as? String,
                      payload.contains("\"\(activityID)\"") else { return }
                lock.lock()
                payloads.append(payload)
                lock.unlock()
            }
        }

        deinit {
            if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        }

        var received: [String] {
            lock.lock()
            defer { lock.unlock() }
            return payloads
        }

        /// Waits up to `seconds` for a notification; returns at once when one has arrived.
        func wait(seconds: TimeInterval) -> [String] {
            let deadline = Date().addingTimeInterval(seconds)
            while received.isEmpty, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return received
        }
    }

    /// Enough marks to pass every character limit and be far over 4096 bytes.
    private static let oversizedTitle = "a" + String(repeating: "\u{0301}", count: 5000)

    @Test func theNotificationsTheseTestsWatchForAreHeard() throws {
        // Without this, "posts nothing" below could pass because nothing is listening.
        let id = "boundary-control-\(UUID().uuidString.lowercased())"
        let heard = ActivityNotifications(activityID: id)
        let result = try Self.run(["activity", "start", id, "--title", "Fits"])
        #expect(result.status == 0)
        #expect(result.standardError.isEmpty)
        #expect(heard.wait(seconds: 5).count == 1)
    }

    @Test(arguments: ["start", "update"])
    func anOversizedActivityExitsWithTwoSaysWhyAndPostsNothing(action: String) throws {
        let id = "boundary-\(action)-\(UUID().uuidString.lowercased())"
        let heard = ActivityNotifications(activityID: id)
        let result = try Self.run(["activity", action, id, "--title", Self.oversizedTitle])

        #expect(result.status == 2)
        // One short line that says what is wrong, never the oversized title itself.
        #expect(result.standardError.hasPrefix("lilt: payload: larger than 4096 bytes"))
        #expect(result.standardError.hasSuffix("\n"))
        #expect(result.standardError.utf8.count < 200)
        #expect(!result.standardError.contains("\u{0301}"))
        // Anything posted would be heard within a moment (the control test waits for it).
        // Counted rather than compared whole, so a failure reports a number, not the payload.
        let posted = heard.wait(seconds: 1).count
        #expect(posted == 0)
    }
}
