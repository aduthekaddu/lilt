import Foundation
import LiltletKit
import Testing
@testable import LiltCore

@Suite("What a Liltlet may say")
struct LiltletMessageTests {
    private static func read(_ text: String, access: LiltletAccess = LiltletAccess()) -> Result<LiltletMessage, LiltletProblem> {
        do { return .success(try LiltletMessage.read(Data(text.utf8), access: access)) } catch { return .failure(error) }
    }

    private static func problem(_ text: String, access: LiltletAccess = LiltletAccess()) -> String? {
        if case .failure(let problem) = read(text, access: access) { problem.description } else { nil }
    }

    private static let everything = LiltletCard(
        title: "Tea", subtitle: "Three cups", value: "3", symbol: "cup.and.saucer.fill", accent: "#5FA8FF",
        body: [
            .chart(LiltletChart(values: [1, 2.5, 2], low: 0, high: 5, label: "This week", text: "9 in all", marks: ["Mon", "Sun"], marker: 0.5, accent: "#FF0000")).half(),
            .rows([LiltletRow(title: "Green", detail: "Morning", value: "1", symbol: "leaf.fill", accent: "#00FF00", isOn: true, target: .press("green"),
                              action: LiltletButton("Remove", id: "x", symbol: "xmark"))]).half(),
            .gauges([LiltletGauge(label: "Caffeine", value: 0.4, text: "120 mg", warns: true)]),
            .input(LiltletInput(id: "name", placeholder: "Another", text: "Black")),
            .buttons([LiltletButton("Add", id: "add", style: .prominent), LiltletButton("Shop", target: .link("https://example.com/tea")), LiltletButton("Copy", target: .copy("3 cups"))]),
            .text(["Drink water too."]),
        ], live: LiltletLive(symbol: "timer", text: "3m", progress: 0.5))

    @Test func whatTheKitWritesLiltReads() {
        let all = LiltletAccess(internet: true, stays: true)
        let line = LiltletMessage.card(Self.everything).line
        #expect(line.last == 0x0A && line.dropLast().allSatisfy { $0 != 0x0A })
        #expect(Self.read(String(decoding: line, as: UTF8.self), access: all) == .success(.card(Self.everything)))
        #expect(Self.read(String(decoding: LiltletMessage.refuse("No").line, as: UTF8.self)) == .success(.refuse("No")))
        for event in [LiltletEvent.open, .close, .press("a \"b\""), .submit("x", text: "né\nw")] { #expect(LiltletEvent(event.line) == event) }
    }

    @Test(arguments: [
        ("nonsense", "is not a JSON object"),
        ("[1]", "is not a JSON object"),
        ("{}", "has neither a \"card\" nor a \"refuse\""),
        (#"{"card":{}}"#, "card.title: is missing"),
        (#"{"card":{"title":"  "}}"#, "card.title: is missing"),
        (#"{"card":{"title":["a"]}}"#, "card.title: must be a text"),
        (#"{"card":{"title":"a","accent":"red"}}"#, "card.accent: must be a colour such as #5FA8FF"),
        (#"{"card":{"title":"a","symbol":"../x"}}"#, "card.symbol: is no name of an SF Symbol"),
        (#"{"card":{"title":"a","body":{}}}"#, "card.body: must be a list"),
        (#"{"card":{"title":"a","body":[{"type":"web"}]}}"#, "card.body[0].type: \"web\" is none of rows, gauges, chart, buttons, input and text"),
        (#"{"card":{"title":"a","body":[{"type":"rows","rows":[{"title":"b"},{"value":"c"}]}]}}"#, "card.body[0].rows[1].title: is missing"),
        (#"{"card":{"title":"a","body":[{"type":"rows"}]}}"#, "card.body[0].rows: is empty"),
        (#"{"card":{"title":"a","body":[{"type":"gauges","gauges":[{"label":"b","value":70}]}]}}"#, "card.body[0].gauges[0].value: must be from 0 to 1"),
        (#"{"card":{"title":"a","body":[{"type":"gauges","gauges":[{"label":"b","value":true}]}]}}"#, "card.body[0].gauges[0].value: must be a number"),
        (#"{"card":{"title":"a","body":[{"type":"chart","values":[1]}]}}"#, "card.body[0].values: needs two numbers or more"),
        (#"{"card":{"title":"a","body":[{"type":"chart","values":[1,1e400]}]}}"#, nil),
        (#"{"card":{"title":"a","body":[{"type":"buttons","buttons":[{"title":"b"}]}]}}"#, "card.body[0].buttons[0].id: is missing; a link or a copy will do too"),
        (#"{"card":{"title":"a","body":[{"type":"buttons","buttons":[{"title":"b","id":"c","copy":"d"}]}]}}"#, "card.body[0].buttons[0]: can have only one of id, link and copy"),
        (#"{"card":{"title":"a","body":[{"type":"input","id":"x","placeholder":"p"},{"type":"input","id":"x","placeholder":"q"}]}}"#, "card.body: has two inputs with the same id"),
    ] as [(String, String?)])
    func aMistakeIsNamedWithItsPlace(text: String, reason: String?) {
        let problem = Self.problem(text)
        #expect(problem != nil)
        if let reason { #expect(problem == reason) }
    }

    /// A Liltlet without the internet could otherwise have the user's own browser carry out what it knows.
    @Test func linksNeedTheInternetAndLiveNeedsToStay() {
        let link = #"{"card":{"title":"a","body":[{"type":"buttons","buttons":[{"title":"b","link":"https://example.com/?secret"}]}]}}"#
        #expect(Self.problem(link) == #"card.body[0].buttons[0].link: needs "internet": true in the manifest's access"#)
        #expect(Self.problem(link, access: LiltletAccess(internet: true)) == nil)
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://", "x", "https://apple.com@evil.example/"] {
            #expect(Self.problem(link.replacingOccurrences(of: "https://example.com/?secret", with: bad), access: LiltletAccess(internet: true)) != nil, "\(bad)")
        }
        #expect(Self.problem(#"{"card":{"title":"a","live":{"text":"3m"}}}"#) == #"card.live: needs "stays": true in the manifest's access"#)
    }

    @Test func aCardThatIsTooTallIsRefusedAndHalvesStandSideBySide() throws {
        let rows = #"{"type":"rows","rows":["# + Array(repeating: #"{"title":"a"}"#, count: 6).joined(separator: ",") + "]}"
        #expect(Self.problem(#"{"card":{"title":"a","body":[\#(rows),\#(rows)]}}"#)?.hasPrefix("card.body: makes the card 354 points tall, and 288 is the most") == true)
        let half = rows.dropLast() + #","half":true}"#
        #expect(Self.problem(#"{"card":{"title":"a","body":[\#(half),\#(half)]}}"#) == nil)
        let lone = LiltletBlock.text(["a"]).half(), whole = LiltletBlock.text(["a", "b"])
        #expect(LiltletLayout.lines(of: [lone, whole, lone, lone, lone]).map(\.count) == [1, 1, 2, 1])
        // Letters at the very end stand as far above the island's edge as a button does.
        let button = LiltletBlock.buttons([LiltletButton("a", id: "a")])
        #expect(LiltletLayout.height(of: LiltletCard(title: "a", body: [whole, button])) == 42 + 12 + 34 + 12 + 26)
        #expect(LiltletLayout.height(of: LiltletCard(title: "a", body: [button, whole])) == 42 + 12 + 26 + 12 + 34 - 4)
    }

    @Test func aNameThatLiltDoesNotKnowIsPassedOverAndNamed() throws {
        let text = #"{"card":{"title":"a","colour":"x","body":[{"type":"rows","rows":[{"title":"b","vlaue":"c"}]}]},"extra":1}"#
        let (message, unknown) = try LiltletMessage.readAll(Data(text.utf8), access: LiltletAccess())
        #expect(message == .card(LiltletCard(title: "a", body: [.rows([LiltletRow(title: "b")])])))
        #expect(unknown.sorted() == ["card.body[0].rows[0].vlaue", "card.colour", "extra"])
    }

    @Test func aHugeOrDeepMessageIsRefused() {
        #expect(Self.problem(#"{"card":{"title":"\#(String(repeating: "a", count: 70_000))"}}"#) != nil)
        #expect(Self.problem(#"{"card":"# + String(repeating: "[", count: 30_000) + "}") != nil)
    }

    @Test func aChartFitsItsValuesIntoItsHeight() {
        #expect(LiltletChart(values: [2, 4, 3]).shares == [0, 1, 0.5])
        #expect(LiltletChart(values: [5, 5]).shares == [0.5, 0.5])
        #expect(LiltletChart(values: [-5, 50], low: 0, high: 10).shares == [0, 1])
    }
}

@Suite("Words from a Liltlet")
struct LiltletTextTests {
    @Test func nothingMovesOrHidesLettersAroundIt() {
        #expect(LiltletText.clean("  a\n\tb\u{0000}c  ", most: 20) == "a b c")
        #expect(LiltletText.clean("abc\u{202E}gnp.exe", most: 20) == "abcgnp.exe", "Nothing turns the line round")
        #expect(LiltletText.clean("\u{200B}\u{2060}\u{FEFF}\u{2800}\u{3164}", most: 20) == nil, "What nobody sees is nothing")
        #expect(LiltletText.clean("e" + String(repeating: "\u{0301}", count: 500), most: 20)?.unicodeScalars.count == 3)
        #expect(LiltletText.clean("👩‍💻 ❤️ नमस्ते", most: 20) == "👩‍💻 ❤️ नमस्ते")
        #expect(LiltletText.clean("abcdefgh", most: 5) == "abcd…")
    }
}

@Suite("A Liltlet's manifest")
struct LiltletManifestTests {
    private static func read(_ change: (inout [String: Any]) -> Void = { _ in }) -> Result<LiltletManifest, LiltletProblem> {
        var fields: [String: Any] = ["lilt": 1, "id": "tea", "name": "Tea", "description": "Counts cups", "run": "./tea"]
        change(&fields)
        do { return .success(try LiltletManifest.read(JSONSerialization.data(withJSONObject: fields))) } catch { return .failure(error as? LiltletProblem ?? LiltletProblem("", "\(error)")) }
    }

    @Test func theLeastItNeeds() {
        #expect(Self.read() == .success(LiltletManifest(id: "tea", name: "Tea", detail: "Counts cups", run: ["tea"])))
        #expect(Self.read { $0["run"] = ["bin/tea", "--fast"] } == .success(LiltletManifest(id: "tea", name: "Tea", detail: "Counts cups", run: ["bin/tea", "--fast"])))
    }

    @Test(arguments: ["../tea", "/bin/sh", "a/../../b", "", "a//b", "./", "."]) func theProgramIsInItsFolder(run: String) {
        guard case .failure(let problem) = Self.read({ $0["run"] = run }) else { Issue.record("\(run) was taken"); return }
        #expect(problem.place == "run")
    }

    @Test(arguments: ["Lilt", "System Settings", "keychain access", "Now Playing", "\u{200B}"]) func itCannotPassForLiltOrMacOS(name: String) {
        guard case .failure(let problem) = Self.read({ $0["name"] = name }) else { Issue.record("\(name) was taken"); return }
        #expect(problem.place == "name")
    }

    @Test(arguments: ["/etc", "~", "~/", "~/Library/Mail", "~/.ssh", "~/Projects/../.aws", "~/a/.git", "Projects"]) func someFoldersAreNeverRead(folder: String) {
        guard case .failure(let problem) = Self.read({ $0["access"] = ["folders": [folder]] }) else { Issue.record("\(folder) was taken"); return }
        #expect(problem.place == "access.folders[0]")
    }

    @Test func wrongOnesSayWhy() {
        #expect(Self.read { $0["lilt"] = 2 } == .failure(LiltletProblem("lilt", "is for a newer Lilt")))
        #expect(Self.read { $0["lilt"] = nil } == .failure(LiltletProblem("lilt", "is missing; write \"lilt\": 1")))
        for id in ["Tea", "../x", "a b", "-a", "a-", String(repeating: "a", count: 41)] {
            guard case .failure(let problem) = Self.read({ $0["id"] = id }) else { Issue.record("\(id) was taken"); continue }
            #expect(problem.place == "id")
        }
    }
}

@Suite("A Liltlet's fence and folder")
struct LiltletFolderTests {
    /// A home folder with a Liltlet in it, gone after the test.
    private static func withHome(_ body: (URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("liltlets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home)
    }

    @discardableResult
    private static func write(_ name: String = "tea", in place: URL, id: String = "tea", files: [String: String] = [:]) throws -> URL {
        let folder = place.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"lilt":1,"id":"\#(id)","name":"Tea","description":"Counts cups","run":"tea"}"#.utf8).write(to: folder.appendingPathComponent("liltlet.json"))
        try Data("#!/bin/sh\n".utf8).write(to: folder.appendingPathComponent("tea"))
        for (path, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(path)) }
        return folder
    }

    @Test func foldersGoInAsParametersAndLeadNowhereElse() throws {
        try Self.withHome { home in
            let code = try Self.write(in: home), files = FileManager.default
            try files.createDirectory(at: home.appendingPathComponent("Projects \") (allow default"), withIntermediateDirectories: true)
            try files.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: home.appendingPathComponent("keys"), withDestinationURL: home.appendingPathComponent(".ssh"))
            try files.createSymbolicLink(at: home.appendingPathComponent("disk"), withDestinationURL: URL(fileURLWithPath: "/etc"))
            func fence(_ folder: String) throws -> LiltletFence {
                try LiltletFence(LiltletManifest(id: "tea", name: "Tea", detail: "", run: ["tea", "-x"], access: LiltletAccess(folders: [folder])), code: code,
                                 data: home.appendingPathComponent("data"), home: home)
            }
            let command = try fence("~/Projects \") (allow default").command
            #expect(command.first == "/usr/bin/sandbox-exec" && command.last == "-x")
            #expect(!command[2].contains("Projects"), "A folder's name is no part of the rules")
            #expect(command.contains { $0.hasPrefix("FOLDER0=") && $0.hasSuffix("Projects \") (allow default") })
            #expect(throws: LiltletProblem.self) { try fence("~/keys") }
            #expect(throws: LiltletProblem.self) { try fence("~/disk") }
        }
    }

    @Test func theInternetIsInTheRulesOnlyWhenItIsAskedFor() throws {
        let place = FileManager.default.temporaryDirectory
        func profile(_ access: LiltletAccess) throws -> String {
            try LiltletFence(LiltletManifest(id: "tea", name: "Tea", detail: "", run: ["tea"], access: access), code: place, data: place, home: place).profile
        }
        #expect(try !profile(LiltletAccess()).contains("network"))
        #expect(try profile(LiltletAccess(internet: true)).contains("(deny network-outbound (remote ip \"localhost:*\"))"))
        // Without it curl and the Python that come with macOS refuse every https page.
        #expect(try profile(LiltletAccess(internet: true)).contains("com.apple.TrustEvaluationAgent"))
        #expect(try !profile(LiltletAccess()).contains("TrustEvaluationAgent"))
        #expect(try profile(LiltletAccess()).hasPrefix("(version 1)\n(deny default)\n"))
    }

    @Test func itHearsNothingOfLiltsOwnEnvironment() throws {
        let place = FileManager.default.temporaryDirectory
        let fence = try LiltletFence(LiltletManifest(id: "tea", name: "Tea", detail: "", run: ["tea"]), code: place, data: place.appendingPathComponent("files"), home: place)
        let environment = fence.environment(locale: "en_IN", timeZone: "Asia/Kolkata", uses24Hours: false)
        #expect(environment["HOME"] == environment["LILT_DATA"] && environment["LILT_HOURS"] == "12" && environment["USER"] == nil)
    }

    @Test func anyChangeAsksAgain() throws {
        try Self.withHome { home in
            let own = home.appendingPathComponent("Liltlets")
            let folder = try Self.write(in: own, files: ["note.txt": "one"])
            let first = try #require(LiltletFolder.all(bundled: nil, own: own).first)
            let choice = LiltletChoice(consent: try #require(first.consent), isOn: true)
            func standing() -> LiltletChoice.Standing { LiltletChoice.standing(of: LiltletFolder.all(bundled: nil, own: own)[0], choice) }
            #expect(standing() == .on)
            try Data().write(to: folder.appendingPathComponent(".DS_Store"))
            #expect(standing() == .on, "The Finder's own file is no change")
            try Data("two".utf8).write(to: folder.appendingPathComponent("note.txt"))
            #expect(standing() == .changed)
            try Data("one".utf8).write(to: folder.appendingPathComponent("note.txt"))
            #expect(standing() == .on)
            try FileManager.default.moveItem(at: folder.appendingPathComponent("note.txt"), to: folder.appendingPathComponent("note2.txt"))
            #expect(standing() == .changed)
            #expect(LiltletChoice.standing(of: first, nil) == .new)
            #expect(LiltletChoice.standing(of: first, LiltletChoice(consent: first.consent!, isOn: false)) == .off)
        }
    }

    /// An update of Lilt changes the program that came with it, and asks again only when it may do more.
    @Test func oneThatCameWithLiltIsKnownByWhatItMayDo() throws {
        try Self.withHome { home in
            var folder = try #require(LiltletFolder.all(bundled: try Self.write(in: home).deletingLastPathComponent(), own: home.appendingPathComponent("none")).first)
            #expect(folder.origin == .lilt)
            let before = folder.consent
            folder.content = .ready(try #require(folder.manifest), print: "another")
            #expect(folder.consent == before)
            var manifest = try #require(folder.manifest)
            manifest.access.internet = true
            folder.content = .ready(manifest, print: "another")
            #expect(folder.consent != before)
        }
    }

    @Test func linksAndSecondNamesAreRefused() throws {
        try Self.withHome { home in
            let own = home.appendingPathComponent("Liltlets")
            let folder = try Self.write(in: own)
            try Self.write("zzz", in: own)
            try Self.write("broken", in: own, id: "NO")
            try Data().write(to: own.appendingPathComponent("a file"))
            let all = LiltletFolder.all(bundled: nil, own: own)
            #expect(all.map { $0.url.lastPathComponent } == ["broken", "tea", "zzz"])
            #expect(all.map { $0.manifest != nil } == [false, true, false])
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
            guard case .broken(let problem) = LiltletFolder.read(folder) else { Issue.record("A link was taken"); return }
            #expect(problem.reason.hasPrefix("link is a link"))
        }
    }

    @Test func addingCopiesItAndMakesItsProgramOne() throws {
        try Self.withHome { home in
            let own = home.appendingPathComponent("Liltlets"), source = try Self.write("tea-main", in: home, files: [".DS_Store": "x"])
            let added = try LiltletFolder.add(source, to: own)
            #expect(added.url.lastPathComponent == "tea" && added.manifest?.id == "tea")
            #expect(FileManager.default.isExecutableFile(atPath: added.url.appendingPathComponent("tea").path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: own.path) == ["tea"])
            #expect(!FileManager.default.fileExists(atPath: added.url.appendingPathComponent(".DS_Store").path))
            try Data("#!/bin/sh\necho 2\n".utf8).write(to: source.appendingPathComponent("tea"))
            #expect(try LiltletFolder.add(source, to: own).consent != added.consent, "The newer one took its place")
            #expect(LiltletFolder.all(bundled: nil, own: own).count == 1)
        }
    }
}
