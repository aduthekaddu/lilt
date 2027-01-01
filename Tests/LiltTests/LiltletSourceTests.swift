import AppKit
import LiltCore
import LiltletKit
import Testing
@testable import Lilt

/// Liltlets on the real island, with real programs behind the real fence.
@MainActor
@Suite("Liltlets on the island")
struct LiltletSourceTests {
    private let controller = IslandController(notch: NotchMetrics(width: 185, height: 32, hasNotch: true), behavior: IslandBehavior(haptics: false), motion: MotionSystem())
    private let host: ActivityHost
    private let house = LiltletHouse()

    private static let counter = """
        n=0
        while read -r line; do
            case $line in *'"more"'*) n=$((n + 1)) ;; *'"id":"name"'*) echo '{"refuse":"No such tea"}'; continue ;; esac
            printf '{"card":{"title":"%s cups","body":[{"type":"buttons","buttons":[{"title":"More","id":"more"}]},{"type":"input","id":"name","placeholder":"Tea"}]}}\\n' "$n"
        done
        """

    init() { host = ActivityHost(controller: controller) }

    private func page(_ id: String) -> LiltletPage? {
        if case .liltlet(let page)? = controller.model.activities[LiltletPage.activityID(id)]?.content { page } else { nil }
    }

    /// The source with the folder read and these switched on.
    private func source(on ids: [String]) async throws -> LiltletSource {
        let source = LiltletSource.quiet(house)
        source.start(host)
        try #require(await until { !source.folders.isEmpty })
        for folder in source.folders where ids.contains(folder.id) { source.set(folder, on: true) }
        return source
    }

    @Test func nothingRunsAndNothingShowsUntilItIsSwitchedOn() async throws {
        try house.add("tea", script: Self.counter)
        let source = try await source(on: [])
        defer { source.stop() }
        #expect(source.standing(of: source.folders[0]) == .new)
        #expect(page("tea") == nil)
        source.set(source.folders[0], on: true)
        #expect(page("tea")?.status == .starting)
        #expect(page("tea")?.card == nil, "It runs only once its page is on screen")
        source.set(source.folders[0], on: false)
        #expect(page("tea") == nil)
        #expect(source.standing(of: source.folders[0]) == .off)
    }

    @Test func aPressGoesToTheProgramAndItsAnswerComesBack() async throws {
        try house.add("tea", script: Self.counter)
        let source = try await source(on: ["tea"])
        defer { source.stop() }
        let id = LiltletPage.activityID("tea")
        source.lookAt { $0 == id }
        #expect(await until { page("tea")?.card?.title == "0 cups" })
        // A button may not be pressed in the moment it comes.
        try await Task.sleep(for: .milliseconds(350))
        source.ask(.press(.press("more")), of: id)
        #expect(page("tea")?.waiting == .target(.press("more")))
        #expect(await until { page("tea")?.card?.title == "1 cups" })
        #expect(page("tea")?.waiting == nil)
        // The keyboard's way.
        source.perform("press:more", on: id)
        #expect(await until { page("tea")?.card?.title == "2 cups" })
        source.ask(.submit("name", "mud"), of: id)
        #expect(await until { page("tea")?.refusal?.reason == "No such tea" })
        #expect(page("tea")?.card?.title == "2 cups", "The card stays while the field says what is wrong")
    }

    /// The second acceptance check of the issue: what goes wrong with one is on its own card alone.
    @Test func aCrashOrAHangMarksOnlyItsOwnCard() async throws {
        try house.add("crash", script: "read -r line; echo '{\"card\":{\"title\":\"Fine\"}}'; read -r line; echo 'division by zero' >&2; exit 3")
        try house.add("tea", script: Self.counter)
        try house.add("nonsense", script: "echo hello; sleep 100")
        let source = try await source(on: ["crash", "tea", "nonsense"])
        defer { source.stop() }
        source.lookAt { $0 == LiltletPage.activityID("crash") }
        #expect(await until { page("crash")?.card?.title == "Fine" })
        // Its page closes, and it crashes when it hears so. That is not worth a word: nobody waits for it.
        source.lookAt { $0 == LiltletPage.activityID("nonsense") }
        #expect(await until { page("nonsense")?.status == .failed(.unreadable(LiltletProblem("", "is not a JSON object"))) })
        #expect(source.failures.keys.sorted() == ["nonsense"])
        source.lookAt { $0 == LiltletPage.activityID("tea") }
        #expect(await until { page("tea")?.card?.title == "0 cups" })
        #expect(page("tea")?.status == .ready)
        #expect(page("crash")?.status == .ready)
    }

    @Test func aProgramThatChangedDoesNotStart() async throws {
        let folder = try house.add("tea", script: Self.counter)
        let source = try await source(on: ["tea"])
        defer { source.stop() }
        // Behind Lilt's back, after the folder was read.
        try Data("#!/bin/sh\necho '{\"card\":{\"title\":\"Other\"}}'".utf8).write(to: folder.appendingPathComponent("run"))
        source.lookAt { $0 == LiltletPage.activityID("tea") }
        #expect(await until { page("tea")?.status == .failed(.changed) })
        #expect(page("tea")?.card == nil)
        // Once the folder is read again its page is gone, and it waits for a new yes.
        await withCheckedContinuation { done in source.refresh { done.resume() } }
        #expect(page("tea") == nil)
        #expect(source.standing(of: source.folders[0]) == .changed)
    }

    /// A program that writes without end is held back by its own full connection. The main thread has next to nothing to do.
    @Test func aFloodDoesNotKeepTheIslandBusy() async throws {
        try house.add("flood", script: "exec yes '{\"card\":{\"title\":\"Again\"}}'")
        let source = try await source(on: ["flood"])
        defer { source.stop() }
        source.lookAt { $0 == LiltletPage.activityID("flood") }
        #expect(await until { page("flood")?.card != nil })
        let before = page("flood")?.cards ?? 0
        try await Task.sleep(for: .seconds(1))
        #expect((page("flood")?.cards ?? 0) - before < 30, "A yes writes some hundred thousand lines in that time")
    }

    @Test func aSwitchIsRememberedWithWhatWasAgreedTo() async throws {
        try house.add("tea", script: Self.counter)
        let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)
        let source = LiltletSource.quiet(house)
        source.store = { preferences.liltlets = $0 }
        source.start(host)
        defer { source.stop() }
        try #require(await until { !source.folders.isEmpty })
        source.set(source.folders[0], on: true)
        let consent = try #require(source.folders[0].consent)
        #expect(preferences.liltlets == ["tea": LiltletChoice(consent: consent, isOn: true)])
        #expect(!Preferences.entries.contains { $0.key == Preferences.Key.liltlets.rawValue }, "No settings file switches one on at another Mac")
    }

    @Test func aDroppedFolderIsCopiedAndOffAndAWrongOneSaysWhy() async throws {
        let other = LiltletHouse(), folder = try other.add("tea", name: "Tea", script: Self.counter)
        let source = LiltletSource.quiet(house)
        source.start(host)
        defer { source.stop() }
        source.add(folder)
        #expect(await until { source.folders.map(\.id) == ["tea"] })
        #expect(source.folders.first?.url.deletingLastPathComponent().standardizedFileURL == house.own.standardizedFileURL)
        #expect(page("tea") == nil)
        source.add(other.support)
        #expect(await until { source.problem != nil })
        #expect(source.folders.count == 1)
    }
}
