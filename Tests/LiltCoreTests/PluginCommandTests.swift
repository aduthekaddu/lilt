import Foundation
import LiltletKit
import Testing
@testable import LiltCore

@Suite("lilt plugin")
struct PluginCommandTests {
    @Test(arguments: [("tea-time", "tea-time", "Tea Time"), ("Tea time", "tea-time", "Tea Time"), ("Café 2", "cafe-2", "Café 2")])
    func aNameMakesAFolderAndATitle(words: String, id: String, name: String) throws {
        let starter = try PluginCommand.Starter(words, language: .sh)
        #expect((starter.manifest.id, starter.manifest.name) == (id, name))
        #expect(starter.manifest.access == LiltletAccess(), "It starts with no access at all")
        #expect(Set(starter.files.keys) == [LiltletManifest.fileName, id])
    }

    @Test(arguments: ["", "../..", "日本", "Lilt", String(repeating: "a", count: 50)]) func someNamesAreRefused(words: String) {
        #expect(throws: LiltletProblem.self) { try PluginCommand.Starter(words, language: .sh) }
    }

    /// The program counts, keeps its count and says nothing that Lilt would not know.
    @Test(arguments: PluginCommand.Language.allCases) func theStarterCounts(language: PluginCommand.Language) throws {
        let starter = try PluginCommand.Starter("tea", language: language)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("starter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("tea")
        try Data(#require(starter.files["tea"]).utf8).write(to: program)

        let events = folder.appendingPathComponent("events")
        try Data([LiltletEvent.open, .press("undo"), .press("drink"), .press("drink"), .press("undo"), .close].map(\.line).joined()).write(to: events)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [language == .sh ? "sh" : "python3", program.path]
        process.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin", "LILT_DATA": folder.path]
        (process.standardInput, process.standardOutput) = (try FileHandle(forReadingFrom: events), output)
        try process.run()
        let lines = output.fileHandleForReading.readDataToEndOfFile().split(separator: 0x0A)
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        let values = try lines.map { line in
            let (message, unknown) = try LiltletMessage.readAll(Data(line), access: LiltletAccess())
            #expect(unknown.isEmpty)
            guard case .card(let card) = message else { return "refused" }
            #expect(card.targets == [.press("drink"), .press("undo")])
            return card.value ?? ""
        }
        #expect(values == ["0", "0", "1", "2", "1", "1"])
    }

    @Test func aCardIsDrawnInLetters() {
        let card = LiltletCard(title: "Tea", subtitle: "Today", value: "3", body: [
            .rows([LiltletRow(title: "Green", detail: "Morning", value: "1", isOn: true)]),
            .gauges([LiltletGauge(label: "Goal", value: 0.5)]),
            .chart(LiltletChart(values: [0, 7, 3.5], label: "Week", text: "9")),
            .input(LiltletInput(id: "x", placeholder: "Another")),
            .buttons([LiltletButton("Add", id: "add"), LiltletButton("Copy", target: .copy("x"))]),
            .text(["Water too"]),
        ])
        #expect(PluginCommand.text(card, width: 24) == """
              Tea                    3
              Today

              ● Green  Morning       1

              ██████░░░░░░  50%  Goal

              Week                   9
              ▁█▅

              › Another

              [Add] add   [Copy] copies

              Water too
            """)
    }
}
