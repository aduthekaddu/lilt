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

    private func swipes(_ steps: String) throws -> [String] {
        try problems(#"{"name":"s","steps":["# + steps + #",{"at":9,"action":"end"}]}"#)
    }

    @Test func fingersThatStayDownLiftOnce() throws {
        #expect(try swipes(#"{"at":0,"action":"swipe","dx":-240,"lift":false},{"at":1,"action":"glide","x":9,"y":9},{"at":2,"action":"swipeend"}"#).isEmpty)
        // Fingers that never lift are a case worth driving.
        #expect(try swipes(#"{"at":0,"action":"swipe","dx":-240,"lift":false}"#).isEmpty)
        #expect(try swipes(#"{"at":0,"action":"swipe","lift":false},{"at":1,"action":"swipe"}"#).first?.contains("are down") == true)
        #expect(try swipes(#"{"at":0,"action":"swipeend"}"#).first?.contains("no fingers down") == true)
        #expect(try swipes(#"{"at":0,"action":"swipe","lift":false},{"at":1,"action":"swipeend"},{"at":2,"action":"swipeend"}"#).count == 1)
    }

    @Test func momentumFollowsLiftedFingersAndIsBounded() throws {
        #expect(try swipes(#"{"at":0,"action":"swipe","dx":-240,"momentum":120}"#).isEmpty)
        #expect(try swipes(#"{"at":0,"action":"swipe","momentum":121}"#).first?.contains("0 to 120") == true)
        #expect(try swipes(#"{"at":0,"action":"swipe","momentum":-1}"#).count == 1)
        #expect(try swipes(#"{"at":0,"action":"swipe","lift":false,"momentum":3}"#).first?.contains("lift is false") == true)
    }

    @Test func aSwipeIsBeganChangedAndEndedAndAddsUp() {
        let fingers = ScrollPulse.fingers(dx: 100, dy: -50, duration: 0.2)
        #expect(fingers.map(\.phase) == [1] + Array(repeating: 2, count: 11) + [4])
        #expect(fingers.map { Int($0.dx) }.reduce(0, +) == 100 && fingers.map { Int($0.dy) }.reduce(0, +) == -50)
        #expect(fingers.last == .lifted && fingers.allSatisfy { $0.momentum == 0 })
        // A slow one has more events, not longer pauses between them.
        #expect(ScrollPulse.fingers(dx: 180, dy: 0, duration: 1.5).count == 91)
        #expect(ScrollPulse.fingers(dx: 5, dy: 0, duration: 0.001).map(\.phase) == [1, 2, 4])
    }

    @Test func momentumGoesOnFromTheFingersAndDiesAway() {
        let fingers = ScrollPulse.fingers(dx: -240, dy: 0, duration: 0.2)
        let momentum = ScrollPulse.momentum(count: 4, after: fingers)
        #expect(momentum.map(\.dx) == [-18, -16, -15, -13])
        #expect(momentum.map(\.momentum) == [1, 2, 2, 3] && momentum.allSatisfy { $0.phase == 0 })
        #expect(ScrollPulse.momentum(count: 0, after: fingers).isEmpty)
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
