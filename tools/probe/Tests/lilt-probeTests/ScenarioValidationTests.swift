import Foundation
import Testing
@testable import lilt_probe

/// Scenario checks that run before any input. None of these tests runs a scenario.
@Suite("Scenario validation")
struct ScenarioValidationTests {
    private func scenario(_ json: String) throws -> Scenario {
        try JSONDecoder().decode(Scenario.self, from: Data(json.utf8))
    }

    private func problems(_ json: String, environment: [String: String] = [:]) throws -> [String] {
        ScenarioRunner.problems(in: try scenario(json), defaultOwnerPid: 1, environment: environment)
    }

    @Test func shellTextIsNeverReadForVariables() throws {
        // Locally assigned and defaulted variables are valid shell and need nothing.
        let json = #"{"name":"s","steps":[{"at":0,"action":"shell","command":"track=1; printf '%s' \"$track\" ${OPTIONAL:-fallback}"},{"at":1,"action":"end"}]}"#
        #expect(try problems(json).isEmpty)
    }

    @Test func requiredVariablesMustBeSet() throws {
        let json = #"{"name":"s","requires":["LILT_CLI","OTHER"],"steps":[{"at":0,"action":"shell","command":"\"$LILT_CLI\" close"},{"at":1,"action":"end"}]}"#
        #expect(try problems(json) == ["requires: LILT_CLI is not set", "requires: OTHER is not set"])
        #expect(try problems(json, environment: ["LILT_CLI": "/bin/echo", "OTHER": "x"]).isEmpty)
    }

    @Test func toolsAndCommandsMustBeExecutableFiles() throws {
        // `_CLI` names, and variables a step runs as its command, must be executable files.
        let cli = #"{"name":"s","requires":["LILT_CLI"],"steps":[{"at":1,"action":"end"}]}"#
        #expect(try problems(cli, environment: ["LILT_CLI": "/etc/hosts"]) == ["requires: LILT_CLI is not an executable file: /etc/hosts"])
        #expect(try problems(cli, environment: ["LILT_CLI": "/bin"]) == ["requires: LILT_CLI is not an executable file: /bin"])
        let runs = #"{"name":"s","requires":["TOOL","LABEL"],"steps":[{"at":0,"action":"shell","command":"${TOOL} \"$LABEL\""},{"at":1,"action":"end"}]}"#
        #expect(try problems(runs, environment: ["TOOL": "/etc/hosts", "LABEL": "plain text"]) == ["requires: TOOL is not an executable file: /etc/hosts"])
    }

    @Test func requirementsAreVariableNames() throws {
        let json = #"{"name":"s","requires":["NOT A NAME"],"steps":[{"at":1,"action":"end"}]}"#
        #expect(try problems(json).first?.contains("not an environment variable name") == true)
    }

    @Test func stepTimesAndCaptureSizesAreBounded() throws {
        #expect(try problems(#"{"name":"s","steps":[{"at":601,"action":"end"}]}"#).count == 1)
        #expect(try problems(#"{"name":"s","steps":[{"at":600,"action":"end"}]}"#).isEmpty)
        let big = #"{"name":"s","capture":{"rect":[0,0,2100,400],"scale":4},"steps":[{"at":1,"action":"end"}]}"#
        #expect(try problems(big).first?.contains("8192") == true)
        let fits = #"{"name":"s","capture":{"rect":[0,0,2048,400],"scale":4},"steps":[{"at":1,"action":"end"}]}"#
        #expect(try problems(fits).isEmpty)
    }

    @Test func theFeaturesScenarioDeclaresTheCLI() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../research/scenarios/features.json").standardized
        let features = try JSONDecoder().decode(Scenario.self, from: Data(contentsOf: url))
        #expect(features.requires == ["LILT_CLI"])
        #expect(!ScenarioRunner.problems(in: features, defaultOwnerPid: 1, environment: [:]).isEmpty)
        #expect(ScenarioRunner.problems(in: features, defaultOwnerPid: 1, environment: ["LILT_CLI": "/bin/echo"]).isEmpty)
    }
}
