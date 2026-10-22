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

    @Test func anOpenSwipeNeedsAnEndAndMomentumFollowsTheLift() throws {
        let open = #"{"name":"s","steps":[{"at":0,"action":"swipe","dx":-40,"dy":0,"lift":false},{"at":1,"action":"end"}]}"#
        #expect(try problems(open).isEmpty)
        let again = #"{"name":"s","steps":[{"at":0,"action":"swipe","lift":false},{"at":0.2,"action":"swipe"},{"at":1,"action":"end"}]}"#
        #expect(try problems(again).first?.contains("still open") == true)
        let early = #"{"name":"s","steps":[{"at":0,"action":"swipeend"},{"at":1,"action":"end"}]}"#
        #expect(try problems(early).first?.contains("no open swipe") == true)
        let both = #"{"name":"s","steps":[{"at":0,"action":"swipe","lift":false,"momentum":3},{"at":1,"action":"end"}]}"#
        #expect(try problems(both).first?.contains("ended phase") == true)
        let many = #"{"name":"s","steps":[{"at":0,"action":"swipe","momentum":61},{"at":1,"action":"end"}]}"#
        #expect(try problems(many).first?.contains("0 to 60") == true)
        let held = #"{"name":"s","steps":[{"at":0,"action":"swipe","lift":false},{"at":0.4,"action":"swipeend","momentum":4},{"at":1,"action":"end"}]}"#
        #expect(try problems(held).isEmpty)
        let plain = #"{"name":"s","steps":[{"at":0,"action":"swipe","dx":10,"dy":-4},{"at":1,"action":"end"}]}"#
        #expect(try problems(plain).isEmpty)
    }

    @Test func scrollPlansKeepTodayAndAddTheLift() {
        let full = ScrollPlan.gesture(dx: 100, dy: -50, steps: 12, lift: true)
        #expect(full.pulses.count == 13)
        #expect(full.pulses.first?.phase == 1)
        #expect(full.pulses.last?.phase == 4)
        #expect(full.pulses.last?.deltaX == 0)
        #expect(full.pulses.dropLast().map(\.deltaX).reduce(0, +) == 100)
        #expect(full.pulses.dropLast().map(\.deltaY).reduce(0, +) == -50)
        let resting = ScrollPlan.gesture(dx: 100, dy: -50, steps: 12, lift: false)
        #expect(resting.pulses.count == 12)
        #expect(!resting.pulses.contains { $0.phase == 4 })
        #expect(resting.pulses.map(\.deltaX).reduce(0, +) == 100)
        let decay = ScrollPlan.momentum(count: 3, baseX: 10, baseY: 0)
        #expect(decay.map(\.momentum) == [1, 2, 3])
        #expect(decay.map(\.phase) == [0, 0, 0])
        #expect(decay.map(\.deltaX) == [10, 6, 4])
        #expect(ScrollPlan.momentum(count: 1, baseX: 8, baseY: -4).map(\.momentum) == [1])
        #expect(ScrollPlan.momentum(count: 0, baseX: 8, baseY: 0).isEmpty)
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
