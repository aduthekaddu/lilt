import AppKit
import Foundation
import Testing
@testable import Lilt

@MainActor
@Suite("Live footprint and clipboard shelf")
struct HealthAndClipboardTests {
    @Test func capturesProcessHealthAndComputesDeltaRates() throws {
        let first = try #require(ProcessHealthSnapshot.capture())
        #expect(first.physicalFootprintBytes > 0)

        let second = ProcessHealthSnapshot(
            timestamp: first.timestamp + 2.0,
            physicalFootprintBytes: 24 * 1024 * 1024,
            cpuNanoseconds: first.cpuNanoseconds + 100_000_000,
            packageIdleWakeups: first.packageIdleWakeups + 4,
            interruptWakeups: first.interruptWakeups + 2
        )
        let rates = ProcessHealthRates.compute(from: first, to: second)
        #expect(abs(rates.memoryMB - 24.0) < 0.01)
        #expect(abs(rates.cpuPercent - 5.0) < 0.01)
        #expect(abs(rates.wakeupsPerSecond - 2.0) < 0.01)
    }

    @Test func pastesTextSnippetIntoShelfFile() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("Quick shelf note from test", forType: .string)

        let urls = ClipboardShelf.urlsFromPasteboard(pb)
        defer { for url in urls { try? FileManager.default.removeItem(at: url) } }
        let file = try #require(urls.first)
        #expect(file.pathExtension == "txt")
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(contents == "Quick shelf note from test")
    }
}
