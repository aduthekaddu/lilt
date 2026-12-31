import Foundation
import Testing
@testable import LiltCore

@Suite("Settings backup")
struct SettingsBackupTests {
    private let backup = SettingsBackup(app: "1.2.0", settings: [
        "expandOnHover": .flag(true), "hoverDelay": .number(0.35), "pausedLinger": .number(1), "accentColor": .text("#5C9EFF"), "pageOrder": .list(["home", "shelf"]), "none": .list([]),
    ])

    @Test func aFileComesBackAsItWas() throws {
        #expect(try SettingsBackup(data: backup.data()) == backup)
        #expect(try backup.data() == backup.data())
    }

    @Test func itReadsLikeSettings() throws {
        let text = String(decoding: try backup.data(), as: UTF8.self)
        #expect(text.contains("\"expandOnHover\" : true"))
        #expect(text.contains("\"version\" : 1"))
        #expect(text.hasSuffix("}\n"))
    }

    @Test func aFileThatIsNotLiltsIsRefused() {
        for text in ["", "{}", "[1, 2]", "{\"kind\": \"other\", \"version\": 1, \"settings\": {}}", "{\"kind\": \"lilt-settings\", \"version\": 1}"] {
            #expect(throws: SettingsBackup.Problem.notLilt) { try SettingsBackup(data: Data(text.utf8)) }
        }
    }

    @Test func aFileFarTooLargeIsNotLilts() throws {
        var large = backup
        large.settings["ignoredPlayers"] = .list(Array(repeating: "com.example.player", count: 10_000))
        let data = try large.data()
        #expect(throws: SettingsBackup.Problem.notLilt) { try SettingsBackup(data: data) }
    }

    /// Whatever its settings look like by then.
    @Test func aFileOfALaterLiltSaysSo() {
        #expect(throws: SettingsBackup.Problem.tooNew) {
            try SettingsBackup(data: Data("{\"kind\": \"lilt-settings\", \"version\": 2, \"settings\": [{\"a\": {}}]}".utf8))
        }
    }
}
