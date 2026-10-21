import Foundation
import Testing
@testable import LiltCore

@Suite("lilt command line")
struct CommandLineOptionsTests {
    private func parse(_ arguments: [String]) -> CommandLineOptions? {
        try? CommandLineOptions.parse(arguments)
    }

    @Test func anOptionValueIsNeverReadAsAnOption() {
        let parsed = parse(["activity", "start", "build", "--title", "--pid", "--quiet"])
        #expect(parsed?.positional == ["activity", "start", "build"])
        #expect(parsed?.options == ["title": "--pid", "quiet": "1"])
        #expect(parsed?.pid == nil)
    }

    @Test func pidIsReadAnywhere() {
        #expect(parse(["--pid", "42", "close"]) == CommandLineOptions(positional: ["close"], pid: 42))
        #expect(parse(["close", "--pid", "42"]) == CommandLineOptions(positional: ["close"], pid: 42))
        let parsed = parse(["activity", "start", "build", "--title", "Build", "--pid", "42", "--quiet"])
        #expect(parsed?.pid == 42)
        #expect(parsed?.options == ["title": "Build", "quiet": "1"])
    }

    @Test func positionalArgumentsKeepTheirOrder() {
        #expect(parse(["timer", "25m", "Deep", "work"])?.positional == ["timer", "25m", "Deep", "work"])
    }

    @Test func helpParsesInEveryForm() throws {
        for arguments in [["--help"], ["-h"], ["help"], ["activity", "start", "build", "--help"], ["--pid", "42", "--help"]] {
            let parsed = try CommandLineOptions.parse(arguments)
            #expect(parsed.wantsHelp, "\(arguments)")
        }
        // As an option's value, or later in a timer label, it is not a request for help.
        #expect(try CommandLineOptions.parse(["activity", "start", "x", "--title", "--help"]).wantsHelp == false)
        #expect(try CommandLineOptions.parse(["timer", "5m", "help"]).wantsHelp == false)
    }

    @Test func malformedOptionsAreProblems() {
        #expect(throws: CommandLineOptions.Problem.missingValue("title")) {
            try CommandLineOptions.parse(["activity", "start", "x", "--title"])
        }
        #expect(throws: CommandLineOptions.Problem.missingValue("pid")) {
            try CommandLineOptions.parse(["close", "--pid"])
        }
        #expect(throws: CommandLineOptions.Problem.notAProcessID("0")) {
            try CommandLineOptions.parse(["--pid", "0", "close"])
        }
        #expect(throws: CommandLineOptions.Problem.notAProcessID("--quiet")) {
            try CommandLineOptions.parse(["close", "--pid", "--quiet"])
        }
    }

    @Test func unknownOptionsAreProblems() throws {
        // A typo would otherwise publish the activity without the requested progress.
        #expect(throws: CommandLineOptions.Problem.unknownOption("progres")) {
            try CommandLineOptions.parse(["activity", "start", "build", "--title", "B", "--progres", "0.5"]).checkOptions()
        }
        #expect(throws: CommandLineOptions.Problem.unknownOption("title")) {
            try CommandLineOptions.parse(["activity", "end", "build", "--title", "B"]).checkOptions()
        }
        #expect(throws: CommandLineOptions.Problem.unknownOption("quiet")) {
            try CommandLineOptions.parse(["timer", "5m", "--quiet"]).checkOptions()
        }
        #expect(throws: CommandLineOptions.Problem.unknownOption("title")) {
            try CommandLineOptions.parse(["close", "--title", "x"]).checkOptions()
        }
    }

    @Test func everyDocumentedOptionIsAccepted() throws {
        let start = ["activity", "start", "build", "--title", "B", "--subtitle", "S", "--symbol", "hammer", "--progress", "0.5",
                     "--countdown", "5m", "--accent", "#FF9F0A", "--priority", "active", "--expires", "1h",
                     "--client", "ci", "--quiet", "--pid", "42"]
        try CommandLineOptions.parse(start).checkOptions()
        var update = start
        update[1] = "update"
        try CommandLineOptions.parse(update).checkOptions()
        try CommandLineOptions.parse(["activity", "end", "build", "--client", "ci"]).checkOptions()
        try CommandLineOptions.parse(["--pid", "42", "timer", "5m", "Tea"]).checkOptions()
    }
}
