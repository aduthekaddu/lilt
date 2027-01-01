import AppKit
import LiltCore
import Testing
@testable import Lilt

extension PointerTests {
    /// The page buttons of the real island, pressed as a person presses them.
    @MainActor
    @Suite("Page buttons")
    struct PageButtonTests {
        /// An island that a hover has just opened on Home, and what is sent to it from then on. Its other pages
        /// are timers with these names.
        private func island(_ names: [String], then use: (PointedIsland, @escaping () -> [ExpandedPage]) async throws -> Void) async rethrows {
            let island = PointedIsland()
            defer { island.close() }
            for name in names { _ = island.timers.startTimer(duration: 600, label: name) }
            island.hover()
            island.controller.send(.selectPage(.home))
            await island.until { island.controller.pendingWork == 0 }
            var picked: [ExpandedPage] = []
            island.controller.onEvent = { if case .selectPage(let page) = $0 { picked.append(page) } }
            try await use(island) { picked }
        }

        private func page(_ name: String, in island: PointedIsland) throws -> ExpandedPage {
            try #require(PageLabel.labels(for: island.controller.model).first { $0.title == name }).page
        }

        /// SwiftUI can take a few updates to hand the page's buttons over.
        private func button(_ name: String, in island: PointedIsland) async throws -> SpokenElement {
            var spoken: [SpokenElement] = []
            for _ in 0..<50 {
                spoken = await island.pointer.spoken()
                if let button = spoken.first(where: {
                    $0.words == name && $0.can(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                }) { return button }
                await island.pointer.settle(0.02)
            }
            return try #require(nil, "No button \(name) on the \(island.controller.state.presentation.kind) island, only \(spoken.map(\.words)).")
        }

        private func middle(of name: String, in island: PointedIsland) async throws -> CGPoint {
            let button = try await button(name, in: island)
            let area = island.pointer.area(of: button)
            return CGPoint(x: area.midX, y: area.midY)
        }

        @Test func aPressChangesThePageOnceAndBeforeItEnds() async throws {
            try await island(["Tea", "Eggs"]) { island, picked in
                let tea = try page("Tea", in: island), eggs = try page("Eggs", in: island)
                let teaButton = try await middle(of: "Tea", in: island), eggsButton = try await middle(of: "Eggs", in: island)

                await island.pointer.press(teaButton)
                #expect(picked() == [tea])
                #expect(island.controller.model.expansion.page == tea)
                await island.pointer.settle(0.6)
                #expect(picked() == [tea], "A held press went on to another page.")
                // Off the button, over the next one, back, and up over the page's empty part.
                await island.pointer.drag(to: eggsButton)
                await island.pointer.drag(to: teaButton)
                await island.pointer.release(CGPoint(x: teaButton.x, y: teaButton.y + 40))
                #expect(picked() == [tea])
                #expect(island.controller.model.isExpanded, "The press closed the island.")

                await island.pointer.click(eggsButton)
                #expect(picked() == [tea, eggs])
                #expect(island.controller.model.isExpanded)
            }
        }

        /// As the app hands on a move: to the settings, which hand the new order to the island.
        private func takesMoves(_ island: PointedIsland) {
            var toolbox = Toolbox()
            island.actions.movePage = { [controller = island.controller] in
                toolbox.move($0, behind: $1, shown: $2)
                controller.send(.setBehavior(IslandBehavior(haptics: false, toolbox: toolbox)))
            }
        }

        @Test func aHeldButtonStaysPutWhenAnotherPageEnds() async throws {
            try await island(["Tea", "Eggs"]) { island, _ in
                let labels = PageLabel.labels(for: island.controller.model)
                try #require(labels.count == 3)
                guard case .activity(let ending) = labels[1].page else {
                    Issue.record("Expected a timer before Home.")
                    return
                }
                let first = try await middle(of: labels[0].title, in: island)
                let last = try await middle(of: "Home", in: island)
                var ticks = 0, moves = 0
                island.actions.tick = { ticks += 1 }
                island.actions.movePage = { _, _, _ in moves += 1 }
                await island.pointer.press(first)
                await island.until { ticks > 0 }
                #expect(ticks > 0)
                island.controller.send(.end(ending))
                await island.until { island.controller.pendingWork == 0 }
                let home = try await middle(of: "Home", in: island)
                await island.pointer.drag(to: home)
                await island.pointer.drag(to: last)
                await island.pointer.release(last)
                #expect(moves == 0)
            }
        }

        @Test func aButtonThatIsHeldMovesItsPage() async throws {
            try await island(["Tea"]) { island, _ in
                takesMoves(island)
                let tea = try page("Tea", in: island)
                #expect(island.controller.model.pages == [tea, .home])
                let home = try await middle(of: "Home", in: island), first = try await middle(of: "Tea", in: island)
                await island.pointer.press(home)
                await island.pointer.settle(0.4)
                for step in 1...6 { await island.pointer.drag(to: CGPoint(x: home.x + (first.x - home.x) * Double(step) / 6, y: home.y + 2)) }
                #expect(island.controller.model.pages == [.home, tea])
                await island.pointer.release(first)
                await island.pointer.settle(0.6)
                let after = try await middle(of: "Home", in: island)
                #expect(abs(after.x - first.x) < 1, "Home rests at \(after.x), not at \(first.x).")
                #expect(island.controller.model.isExpanded)
            }
        }

        /// The timers keep their order, so the held one goes back. Until then it covers none of them.
        @Test func aTimerHeldOverAnotherDoesNotCoverIt() async throws {
            try await island(["Tea", "Eggs"]) { island, _ in
                takesMoves(island)
                let pages = island.controller.model.pages
                let names = PageLabel.labels(for: island.controller.model).map(\.title)
                let first = try await middle(of: names[0], in: island), second = try await middle(of: names[1], in: island)
                await island.pointer.press(second)
                await island.pointer.settle(0.4)
                // Newer versions of macOS count the way from the first movement after the hold.
                await island.pointer.drag(to: second)
                for step in 1...6 { await island.pointer.drag(to: CGPoint(x: second.x + (first.x - second.x) * Double(step) / 6, y: second.y)) }
                await island.pointer.settle(0.6)
                let held = try await middle(of: names[1], in: island), other = try await middle(of: names[0], in: island)
                #expect(abs(held.x - first.x) < 2 && abs(other.x - second.x) < 2, "The held one is at \(held.x), not \(first.x), the other at \(other.x), not \(second.x).")
                await island.pointer.release(first)
                await island.pointer.settle(0.6)
                let after = try await middle(of: names[1], in: island)
                #expect(abs(after.x - second.x) < 1)
                #expect(island.controller.model.pages == pages)
            }
        }

        @Test(arguments: [false, true])
        func aButtonThatCameLooseLooksIt(reduceMotion: Bool) async throws {
            try await island(["Tea"]) { island, _ in
                takesMoves(island)
                island.controller.updateMotion(MotionSystem(reduceMotion: reduceMotion))
                let home = try await button("Home", in: island)
                let area = island.pointer.area(of: home), middle = CGPoint(x: area.midX, y: area.midY)
                await island.pointer.move(to: middle)
                // Only the symbol: the mark behind it is darker.
                let resting = await island.pointer.rest(of: area, above: 60)
                await island.pointer.press(middle)
                await island.pointer.settle(0.6)
                let loose = await island.pointer.rest(of: area, above: 60)
                await island.pointer.release(middle)
                if reduceMotion {
                    #expect(loose.light < resting.light - resting.light / 10, "It does not show that it is held.")
                } else {
                    #expect(loose.box.width > resting.box.width + 1, "It is \(loose.box.width) wide, and was \(resting.box.width).")
                }
            }
        }

        @Test func aPressThatSlipsMovesNothing() async throws {
            try await island(["Tea"]) { island, _ in
                takesMoves(island)
                let pages = island.controller.model.pages
                let home = try await middle(of: "Home", in: island), first = try await middle(of: "Tea", in: island)
                await island.pointer.press(home)
                await island.pointer.drag(to: first)
                await island.pointer.release(first)
                await island.pointer.settle(0.4)
                #expect(island.controller.model.pages == pages)
            }
        }

        @Test func voiceOverPressesAPageButton() async throws {
            try await island(["Tea"]) { island, picked in
                let button = try await button("Tea", in: island)
                button.press()
                await island.pointer.settle()
                #expect(try picked() == [page("Tea", in: island)])
            }
        }

        /// The menu holds the island open from when it shows until it closes, and takes the mouse meanwhile.
        @Test func theMorePagesMenuOpensAsTheButtonComesUp() async throws {
            var offered: [[String]] = []
            try await island(["Tea", "Eggs", "Rice", "Pasta", "Bread"]) { island, picked in
                island.actions.showPageMenu = { pages, _ in offered.append(pages.map(\.title)) }
                let more = try await middle(of: "More pages", in: island)
                await island.pointer.press(more)
                #expect(offered.isEmpty)
                await island.pointer.release(more)
                #expect(offered.count == 1)
                #expect(offered.first?.last == "Home")
                #expect(picked().isEmpty)
                #expect(island.controller.model.isExpanded)
            }
        }
    }
}
