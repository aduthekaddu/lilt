import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

extension PointerTests {
    /// The Toolbox page used as a person uses it: rows dragged, switches pressed, and grips moved by VoiceOver.
    @MainActor
    @Suite("Toolbox page")
    struct ToolboxPageTests {
        private let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)

        private func open(then use: (OffscreenPointer) async throws -> Void) async rethrows {
            preferences.toolbox = Toolbox()
            preferences.haptics = false
            let page = ToolboxSettings(preferences: preferences, isOnScreen: false).formStyle(.grouped)
            let pointer = OffscreenPointer(page, size: CGSize(width: 540, height: 1300))
            defer { pointer.close() }
            await pointer.settle(0.3)
            try await use(pointer)
        }

        private func element(_ words: String, in pointer: OffscreenPointer) async throws -> SpokenElement {
            var spoken: [SpokenElement] = []
            for _ in 0..<50 {
                spoken = await pointer.spoken()
                if let found = spoken.first(where: { $0.words == words }) { return found }
                await pointer.settle(0.02)
            }
            return try #require(nil, "No \(words), only \(spoken.map(\.words).filter { !$0.isEmpty }).")
        }

        @Test func aDraggedPageTakesThePlaceItIsDroppedOn() async throws {
            try await open { pointer in
                let list = PageKind.all
                let grip = pointer.area(of: try await element("Move Timers: 2 of \(list.count)", in: pointer))
                let start = CGPoint(x: grip.midX + 60, y: grip.midY)
                await pointer.press(start)
                for y in stride(from: 6.0, through: 126, by: 6) { await pointer.drag(to: CGPoint(x: start.x, y: start.y + y)) }
                // Three rows down, and the others have made room before it is let go.
                #expect(preferences.toolbox.pageList.firstIndex(of: .part(.timers)) == 4)
                #expect(preferences.toolbox.pageList.filter { $0 != .part(.timers) } == list.filter { $0 != .part(.timers) })
                await pointer.release(CGPoint(x: start.x, y: start.y + 126))
                await pointer.settle(0.6)
                let after = pointer.area(of: try await element("Move Timers: 5 of \(list.count)", in: pointer))
                #expect(abs(after.midY - (grip.midY + 126)) < 1, "It rests at \(after.midY), not in its place at \(grip.midY + 126).")
            }
        }

        @Test func voiceOverMovesAPageAndSaysWhereItIs() async throws {
            try await open { pointer in
                let count = PageKind.all.count
                try await element("Move Home: \(count) of \(count)", in: pointer).decrease()
                await pointer.settle(0.1)
                #expect(preferences.toolbox.pageList.firstIndex(of: .home) == count - 2)
                _ = try await element("Move Home: \(count - 1) of \(count)", in: pointer)
                // The last place is the last place.
                let last = PageKind.all[count - 2]
                try await element("Move \(last.title): \(count) of \(count)", in: pointer).increase()
                await pointer.settle(0.1)
                #expect(preferences.toolbox.pageList.last == last)
            }
        }

        @Test func theEyeHidesAPageAndLeavesItsPartOn() async throws {
            try await open { pointer in
                try await element("Hide the Shelf page", in: pointer).press()
                await pointer.settle(0.1)
                #expect(preferences.toolbox.hidden == [.part(.shelf)])
                #expect(preferences[.shelf])
                try await element("Show the Shelf page", in: pointer).press()
                await pointer.settle(0.1)
                #expect(preferences.toolbox.hidden.isEmpty)
            }
        }
    }

    /// Home's row at every size, with everything on it.
    @MainActor
    @Suite("Home's tools")
    struct HomeToolTests {
        @Test(arguments: OpenSize.allCases)
        func aFullRowFitsThePageAndNothingOverlaps(_ size: OpenSize) async throws {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.updateOpenSize(size)
            island.controller.send(.setBehavior(IslandBehavior(haptics: false, toolbox: Toolbox(chosenTools: HomeTool.allCases))))
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.5)
            let names = ["Start focus session", "Stay awake", "5 minute timer", "10 minute timer", "25 minute timer", "Another timer", "Clipboard", "Notes", "Settings"]
            let spoken = await island.pointer.spoken()
            let areas = try names.map { name in
                island.pointer.area(of: try #require(spoken.first { $0.words == name && $0.can(#selector(NSAccessibilityProtocol.accessibilityPerformPress)) }, "\(name) is missing."))
            }
            let canvas = island.controller.canvasSize.width
            let page = IslandLayout.expandedSize(for: .home, activity: nil, notch: NotchMetrics(width: 185, height: 32, hasNotch: true), openSize: size).width
            let inset = (canvas - page) / 2 + size.scale(IslandLayout.pageInset)
            #expect(areas.first!.minX >= inset - 1)
            #expect(areas.last!.maxX <= canvas - inset + 1, "The row is \(areas.last!.maxX - (canvas - inset)) too long.")
            for (one, next) in zip(areas, areas.dropFirst()) { #expect(next.minX - one.maxX > size.scale(6) - 1) }
            // There is no room for their words, so they are round.
            for index in [0, 1, 6, 7, 8] { #expect(abs(areas[index].width - size.scale(26)) < 1) }
        }

        @Test(arguments: OpenSize.allCases)
        func theFirstToolsHaveTheirWords(_ size: OpenSize) async throws {
            let island = PointedIsland()
            defer { island.close() }
            island.controller.updateOpenSize(size)
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.5)
            let spoken = await island.pointer.spoken()
            let focus = island.pointer.area(of: try #require(spoken.first { $0.words == "Start focus session" }))
            let awake = island.pointer.area(of: try #require(spoken.first { $0.words == "Stay awake" }))
            #expect(focus.width > size.scale(60) && awake.width > size.scale(90))
        }

        @Test func aNewToolComesToTheOpenIslandAtOnce() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var asked: [ClipboardViewMode] = []
            island.actions.showClipboard = { asked.append($0) }
            await island.open()
            island.controller.send(.selectPage(.home))
            await island.pointer.settle(0.4)
            island.controller.send(.setBehavior(IslandBehavior(haptics: false, toolbox: Toolbox(chosenTools: [.notes]))))
            await island.pointer.settle(0.6)
            let spoken = await island.pointer.spoken()
            #expect(!spoken.contains { $0.words == "Start focus session" })
            try #require(spoken.first { $0.words == "Notes" }).press()
            #expect(asked == [.scratchpad])
        }
    }
}

/// The island beside the switches in Settings.
@MainActor
@Suite("Toolbox preview")
struct ToolboxPreviewTests {
    private let preferences = Preferences(defaults: MemoryDefaults(), macReducesMotion: false)

    private func look() -> ToolboxPreview.Look { ToolboxPreview.Look(preferences, isOnScreen: false) }

    private func pages(_ island: PreviewIsland) -> [String] { island.controller.state.pages.map(\.title) }

    @Test func itHasThePagesInTheOrderOfTheList() {
        let island = PreviewIsland(look())
        let on = { (toolbox: Toolbox) in toolbox.pageList.filter { if case .part(let part) = $0 { toolbox.isOn(part) } else { true } }.map(\.title) }
        #expect(pages(island) == on(preferences.toolbox))
        #expect(pages(island).last == "Home")

        preferences.toolbox.move(.home, to: 0)
        preferences.toolbox.move(.part(.clipboard), to: 1)
        island.show(look())
        #expect(pages(island) == on(preferences.toolbox))

        preferences[.timers] = false
        preferences[.calendar] = true
        island.show(look())
        #expect(pages(island) == on(preferences.toolbox))
        #expect(!pages(island).contains(LiltPart.timers.title))
        #expect(island.controller.model.expansion.page == .home)
    }

    @Test func itLeavesHomeWithHomeAndGoesBackWithIt() {
        let island = PreviewIsland(look())
        preferences.toolbox.setHidden(.home, true)
        island.show(look())
        #expect(!pages(island).contains("Home"))
        for part in LiltPart.allCases { preferences[part] = false }
        island.show(look())
        #expect(pages(island) == ["Home"], "There is always one page.")
        preferences[.shelf] = true
        island.show(look())
        #expect(pages(island) == [LiltPart.shelf.title])
        preferences.toolbox.setHidden(.home, false)
        island.show(look())
        #expect(island.controller.model.expansion.page == .home)
    }

    @Test func itStandsStillAndShowsTheToolsOfHome() async {
        let island = PreviewIsland(look())
        preferences.toolbox.set(.notes, onHome: true)
        preferences[.stayAwake] = false
        island.show(look())
        #expect(island.controller.state.homeTools == [.focus, .timers, .notes])
        #expect(await until { island.controller.pendingWork == 0 }, "Something of it goes on.")
        #expect(island.controller.model.isExpanded)
    }

    @Test func everySymbolIsOnThisMac() {
        for symbol in LiltPart.allCases.map(\.symbol) + PageKind.all.map(\.symbol) + HomeTool.allCases.map(\.symbol) + SettingsPage.allCases.map(\.symbol) {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
    }
}
