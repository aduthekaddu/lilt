import Darwin
import Foundation
import LiltCore
import Testing
@testable import Lilt

@MainActor
@Suite("AgentSource Unix socket end-to-end", .serialized)
struct AgentSourceTests {
    private func connectAndWrite(_ path: String, data: Data) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let pathCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { dst in
                for (i, b) in bytes.enumerated() { dst[i] = CChar(bitPattern: b) }
                dst[bytes.count] = 0
            }
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            close(fd)
            throw CocoaError(.fileReadUnknown)
        }
        var framed = data
        if framed.last != 0x0A { framed.append(0x0A) }
        framed.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = Darwin.write(fd, base, framed.count)
            }
        }
        return fd
    }

    nonisolated private static func readAll(_ fd: Int32) -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 { out.append(contentsOf: buf[0..<n]) }
            else { break }
        }
        return out
    }

    @Test func blockingApprovalStreamsOverUnixSocketAndRepliesOnAllow() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-sock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("lilt.sock").path

        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem()
        )
        let host = ActivityHost(controller: controller)
        let source = AgentSource(socketPath: sockPath)
        source.start(host)
        defer { source.stop() }

        let payload = try JSONSerialization.data(withJSONObject: [
            "agent": "claude",
            "cwd": "/tmp/demo-project",
            "payload": [
                "session_id": "s-sock",
                "hook_event_name": "PermissionRequest",
                "tool_name": "Bash",
                "tool_input": ["command": "swift test"],
            ],
        ])

        let clientFD = try connectAndWrite(sockPath, data: payload)
        defer { close(clientFD) }

        let activityID = ActivityID("agent:s-sock")
        let appeared = await until(looks: 200) {
            controller.model.activities[activityID] != nil
        }
        #expect(appeared)
        #expect(controller.model.activities[activityID]?.holdsPeek == true)

        let replyBox = ReplyBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            replyBox.data = Self.readAll(clientFD)
            done.signal()
        }

        source.perform(AgentActionID.allow, on: activityID)

        let waited = await until(looks: 200) { done.wait(timeout: .now()) == .success }
        #expect(waited)
        let json = try #require(try JSONSerialization.jsonObject(with: replyBox.data) as? [String: Any])
        let hookOut = try #require(json["hookSpecificOutput"] as? [String: Any])
        let decision = try #require(hookOut["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
    }

    @Test func closingClientSocketClearsPendingApproval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-sock-disc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("lilt.sock").path

        let controller = IslandController(
            notch: NotchMetrics(width: 185, height: 32, hasNotch: true),
            behavior: IslandBehavior(haptics: false),
            motion: MotionSystem()
        )
        let host = ActivityHost(controller: controller)
        let source = AgentSource(socketPath: sockPath)
        source.start(host)
        defer { source.stop() }

        let payload = try JSONSerialization.data(withJSONObject: [
            "agent": "claude",
            "payload": [
                "session_id": "s-disc",
                "hook_event_name": "PermissionRequest",
                "tool_name": "Bash",
                "tool_input": ["command": "ls"],
            ],
        ])

        let clientFD = try connectAndWrite(sockPath, data: payload)
        let activityID = ActivityID("agent:s-disc")
        #expect(await until(looks: 200) { controller.model.activities[activityID]?.holdsPeek == true })

        close(clientFD)
        let cleared = await until(looks: 200) {
            controller.model.activities[activityID]?.holdsPeek == false
        }
        #expect(cleared)
    }
}

private final class ReplyBox: @unchecked Sendable {
    var data = Data()
}
