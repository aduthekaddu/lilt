import AppKit
import LiltCore
import SwiftUI
import Testing
@testable import Lilt

extension PointerTests {
    @MainActor
    @Suite("Clicks that open and pick")
    struct OpenPlayerTests {
        @Test func aClickOnTheCoverOpensThePlayerAndKeepsTheIslandOpen() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var opened: [String] = []
            island.actions.openApp = { opened.append($0) }
            island.controller.send(.upsert(Activity(
                id: "nowplaying", source: "nowplaying", priority: .active,
                content: .nowPlaying(NowPlayingContent(title: "Spring", artist: "A", sourceBundleID: "com.example.player",
                                                       isPlaying: false, duration: 200, elapsedAnchor: Date())),
                startedAt: Date()), alert: false))
            island.controller.send(.selectPage(.activity("nowplaying")))
            await island.open()
            await island.pointer.settle(0.4)
            let cover = try #require(await island.pointer.spoken().first { $0.words.contains("Open player") })
            let area = island.pointer.area(of: cover)
            await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            #expect(opened == ["com.example.player"])
            #expect(island.controller.model.isExpanded)
            // The whole cover answers, not just its middle.
            await island.pointer.click(CGPoint(x: area.minX + 6, y: area.maxY - 6))
            #expect(opened.count == 2)
        }

        @Test func aRequestCanBeHandedToTheAgentsWindow() async throws {
            let island = PointedIsland()
            defer { island.close() }
            var pressed: [String] = []
            island.actions.performAction = { pressed.append($1) }
            let key = AgentSessionKey(agent: .codex, id: "s")
            var session = AgentSession(key: key, project: "lilt", startedAt: Date())
            session.place = AgentPlace(bundleID: "com.apple.Terminal", name: "Terminal")
            session.requests = [AgentRequest(id: "r", subject: .permission(AgentToolCall(name: "Bash", subject: "make", stage: .command(AgentCommand("make"))), warning: nil))]
            island.controller.send(.upsert(Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                                    content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: Date()), alert: false))
            await island.open()
            await island.pointer.settle(0.4)
            let button = try #require(await island.pointer.spoken().first { $0.words.contains("Answer in Terminal") })
            let area = island.pointer.area(of: button)
            await island.pointer.click(CGPoint(x: area.midX, y: area.midY))
            #expect(pressed == [AgentAction.jump(key).id])
        }

        /// The window finds the pop-up's button by its frame, so the frame has to hold the whole name.
        @Test(arguments: ["com.apple.Terminal", "com.googlecode.iterm2", "com.github.wez.wezterm", "com.microsoft.VSCode", "com.vscodium", "com.google.antigravity"])
        func aPopUpNeverCutsTheNameOfTheAgentsWindow(app: String) throws {
            let key = AgentSessionKey(agent: .claude, id: "s")
            var session = AgentSession(key: key, project: "lilt", startedAt: Date())
            session.place = AgentPlace(bundleID: app)
            let activity = Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .active,
                                    content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: Date())
            let jump = try #require(activity.actions.first)
            let needed = NSHostingView(rootView: AgentButton(activity: activity.id, action: jump, isMain: false, height: 24, size: 11).fixedSize()).fittingSize.width
            let frame = try #require(IslandLayout(notch: NotchMetrics(width: 185, height: 32, hasNotch: true)).peekActionFrames(for: activity).first)
            #expect(frame.width >= needed)
        }

        /// Beside Deny it has half a row.
        @Test(arguments: ["com.apple.Terminal", "com.microsoft.VSCode", "com.google.antigravity", "com.anthropic.claudefordesktop"])
        func aPopUpNeverCutsTheWayToTheWindowThatCanAllow(app: String) throws {
            let key = AgentSessionKey(agent: .claude, id: "s")
            var session = AgentSession(key: key, project: "lilt", startedAt: Date())
            session.place = AgentPlace(bundleID: app)
            session.requests = [AgentRequest(id: "r", subject: .permission(AgentToolCall(name: "computer-use request access"), warning: nil), allow: .inItsWindow)]
            let activity = Activity(id: AgentLedger.activityID, source: AgentLedger.source, priority: .urgent,
                                    content: .agents(AgentBoard(sessions: [session], focus: key)), startedAt: Date(), holdsPeek: true)
            let frames = IslandLayout(notch: NotchMetrics(width: 185, height: 32, hasNotch: true)).peekActionFrames(for: activity)
            #expect(activity.actions.map(\.title) == ["Answer in \(AgentPlace(bundleID: app).name)", "Deny"])
            try #require(frames.count == activity.actions.count)
            for (action, frame) in zip(activity.actions, frames) {
                let needed = NSHostingView(rootView: AgentButton(activity: activity.id, action: action, isMain: false, height: AgentPeek.buttonHeight, size: 12).fixedSize()).fittingSize.width
                #expect(frame.width >= needed)
            }
        }

        /// From the face at the top of the tile down to its name.
        @Test(arguments: [12.0, 28.0, 44.0, 60.0])
        func aSkinIsPickedByItsFaceAndByItsName(y: Double) async {
            var picks = 0
            let size = CGSize(width: 60, height: 66)
            let pointer = OffscreenPointer(SkinSwatch(skin: .aurora, selected: false) { picks += 1 }.frame(width: size.width, height: size.height), size: size)
            defer { pointer.close() }
            await pointer.click(CGPoint(x: 30, y: y))
            #expect(picks == 1)
        }

        /// Trackpads without a secondary click use Control for the menu.
        @Test func aControlClickOnAShelfFileAsksForItsMenu() throws {
            final class Below: NSView {
                var asked = 0
                override func rightMouseDown(with event: NSEvent) { asked += 1 }
            }
            let below = Below(), handle = ShelfPickup.Handle()
            below.addSubview(handle)
            var clicks = 0
            handle.click = { _ in clicks += 1 }
            let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            handle.mouseDown(with: press)
            handle.mouseUp(with: press)
            #expect(below.asked == 1)
            #expect(clicks == 0)
        }
    }
}

@MainActor
@Suite("The pulse of the score")
struct ScorePulseTests {
    /// The layer views under the score, which are there only while something pulses.
    private func pulses(_ steps: [AgentStep], isLive: Bool, mode: VisualizerMode) -> Int {
        let view = NSHostingView(rootView: AgentScore(steps: steps, isLive: isLive, places: 8, height: 16).environment(\.visualizerMode, mode))
        view.frame = NSRect(x: 0, y: 0, width: 60, height: 16)
        view.layoutSubtreeIfNeeded()
        func count(_ view: NSView) -> Int { (String(describing: type(of: view)) == "Shade" ? 1 : 0) + view.subviews.map(count).reduce(0, +) }
        return count(view)
    }

    @Test func onlyWhatRunsNowPulses() {
        let running = AgentStep(id: 0, work: .run, outcome: .running, weight: 0.5, callID: "a")
        let alsoRunning = AgentStep(id: 1, work: .read, outcome: .running, weight: 0.5, callID: "b")
        let done = AgentStep(id: 2, work: .edit, outcome: .done, weight: 0.5, callID: "c")
        #expect(pulses([running, alsoRunning], isLive: true, mode: .ticked) == 1)
        #expect(pulses([done], isLive: true, mode: .ticked) == 1)
        #expect(pulses([done], isLive: false, mode: .ticked) == 0)
        #expect(pulses([running], isLive: true, mode: .still) == 0)
    }
}
