import AppKit
import LiltCore
import Testing
@testable import Lilt

/// The open pages as they are drawn at the three open sizes: one design at three scales.
@MainActor
@Suite("Open pages at every size")
struct OpenSizePageTests {
    /// Every page, with whatever changes how tall it is.
    enum Page: CaseIterable, Sendable {
        case home, nowPlaying, shelf, clipboard, dropZone, timer, battery, script, scriptWithProgress, scriptWithButton, scriptWithBoth, longExplanation, files, filesWorking, liltlet, liltletFailed
        case line, lineWithAnswer, lineWithLongText

        @MainActor func open() -> OpenIsland {
            let island = switch self {
            case .home, .dropZone, .line, .lineWithAnswer, .lineWithLongText: OpenIsland(.home)
            case .nowPlaying: OpenIsland(.nowPlaying)
            case .shelf: OpenIsland(.shelf)
            case .clipboard: OpenIsland(.clipboard)
            case .timer: OpenIsland(.timer)
            case .battery: OpenIsland(.battery)
            case .files, .filesWorking: OpenIsland(.files)
            case .liltlet, .liltletFailed: OpenIsland(.liltlet)
            case .script, .scriptWithProgress, .scriptWithButton, .scriptWithBoth, .longExplanation: OpenIsland(.generic)
            }
            switch self {
            case .dropZone: island.controller.send(.dragEntered)
            case .script: island.show(Self.script())
            case .scriptWithProgress: island.show(Self.script(progress: 0.4))
            case .scriptWithButton: island.show(Self.script(button: true))
            case .scriptWithBoth: island.show(Self.script(progress: 0.4, button: true))
            case .longExplanation:
                island.show(Self.script("The disk was not ejected because one or more programs may be using it at the moment.", button: true))
            case .filesWorking: island.show(.files(FileWork(number: 1, kind: .copyText, files: ["/tmp/lilt-no-such.pdf"], phase: .working(0.4))))
            case .liltletFailed: island.show(.liltlet(.failed))
            case .line: island.controller.send(.openLine)
            case .lineWithAnswer: Self.type("18% of 240", on: island)
            case .lineWithLongText: Self.type("(1234567.89 + 98765432.10) * 12.5% + 1000000 - 250000 / 4 + 2^20", on: island)
            case .home, .nowPlaying, .shelf, .clipboard, .timer, .battery, .files, .liltlet: break
            }
            return island
        }

        @MainActor private static func type(_ line: String, on island: OpenIsland) {
            island.controller.send(.openLine)
            for key in line { island.actions.line.type(island.actions.line.text + String(key)) }
        }

        private static func script(_ subtitle: String = "Copying", progress: Double? = nil, button: Bool = false) -> ActivityContent {
            .generic(GenericContent(title: "Backup", subtitle: subtitle, symbol: "externaldrive", progress: progress,
                                    actions: button ? [ActivityAction(id: "eject", title: "Eject", symbol: "eject")] : []))
        }
    }

    private struct Place {
        let name: String
        /// From the middle of the page's top edge, or in the header from its middle, in points of the Standard size.
        var frame: CGRect
        let isPageButton: Bool
    }

    /// The page's outline in the view, below the header.
    private func body(of island: OpenIsland) -> CGRect {
        let geometry = island.controller.state.geometry
        let notch = island.controller.layout.notch.height
        return CGRect(x: (island.controller.canvasSize.width - geometry.width) / 2, y: notch, width: geometry.width, height: geometry.height - notch)
    }

    /// Where a person with a pointer or VoiceOver finds things, and where the elements that travel are drawn
    /// once they have arrived.
    private func places(in island: OpenIsland) async -> [Place] {
        await island.pointer.settle(0.2)
        // On a busy Mac a few looks can fall between two frames, so one that finds nothing new is not enough.
        var last: [MorphFrame]?, still = 0
        await until(looks: 400) {
            let frames = island.controller.state.morphFrames
            still = frames == last ? still + 1 : 0
            last = frames
            return still == 10
        }
        let body = body(of: island), scale = island.controller.layout.openSize.factor
        func place(_ name: String, _ frame: CGRect) -> Place {
            // The header is as tall as the notch at every size, and what is in it is in its middle.
            let isInHeader = frame.maxY <= body.minY + 1
            let top = isInHeader ? body.minY / 2 : body.minY
            return Place(name: name, frame: CGRect(x: (frame.minX - body.midX) / scale, y: (frame.minY - top) / scale,
                                                   width: frame.width / scale, height: frame.height / scale),
                         isPageButton: isInHeader && frame.minX > body.midX)
        }
        var spoken = await island.spoken().filter { !$0.words.isEmpty }.map { place($0.words, island.pointer.area(of: $0)) }
        // The page buttons stand beside the notch, and the notch has one size. So they are measured from the first of them.
        if let first = spoken.filter(\.isPageButton).map(\.frame.minX).min() {
            for index in spoken.indices where spoken[index].isPageButton { spoken[index].frame.origin.x -= first }
        }
        let drawn = island.controller.state.morphFrames.filter { $0.anchor.stage == .expanded }
        #expect(drawn.allSatisfy { body.contains($0.frame) }, "Something is cut.")
        return spoken + drawn.map { place("the drawn \($0.anchor.id.role)", $0.frame) }
    }

    @Test(arguments: Page.allCases)
    func everyPageIsOneDesignAtThreeScales(page: Page) async {
        let island = page.open()
        defer { island.close() }
        island.controller.state.reportsMorphFrames = true
        var looks: [(openSize: OpenSize, places: [Place], space: Double)]
        // Home shows the time. When the minute changes on the way, everything is measured again.
        var minute: Int
        repeat {
            minute = Self.minute
            looks = []
            for openSize in [.standard] + OpenSize.allCases {
                island.controller.updateOpenSize(openSize)
                let places = await places(in: island)
                let body = body(of: island)
                let foot = CGRect(x: body.minX + 12, y: body.maxY - 40, width: body.width - 24, height: 40)
                looks.append((openSize, places, foot.height - (await island.pointer.rest(of: foot)).box.maxY))
            }
        } while minute != Self.minute

        let standard = looks[0].places
        #expect(!standard.isEmpty)
        for (openSize, here, space) in looks {
            #expect(here.map(\.name) == standard.map(\.name))
            for (a, b) in zip(standard, here) {
                // Small letters stand a little wider apart, and places are rounded to half a point.
                let slack = 1.5 + a.frame.width * 0.03
                #expect(abs(a.frame.midX - b.frame.midX) <= slack && abs(a.frame.width - b.frame.width) <= slack
                    && abs(a.frame.midY - b.frame.midY) <= 1.5 && abs(a.frame.height - b.frame.height) <= 1.5,
                    "\(a.name): \(a.frame) at Standard, \(b.frame) at \(openSize).")
            }
            // 14 pt at Standard, as under Now Playing's buttons. Looked at in the picture: letters end up to a point
            // above their line's edge, and the outline is in whole points.
            #expect(abs(space - 14 * openSize.factor) <= 1.5, "\(space) pt under the content at \(openSize).")
        }
    }

    private static var minute: Int { Calendar.current.component(.minute, from: Date()) }
}

extension PointerTests {
    @MainActor
    @Suite("Clicks at every open size")
    struct OpenSizeClickTests {
        /// Play is 38 pt across at Standard, so it ends 17 pt from its middle at Compact and 21 pt at Large.
        @Test(arguments: OpenSize.allCases) func aButtonTakesClicksAsFarAsItIsDrawn(openSize: OpenSize) async throws {
            let island = OpenIsland(.nowPlaying, openSize: openSize)
            defer { island.close() }
            let button = island.pointer.area(of: try #require(await island.spoken().first { $0.words == "Play" }))
            let edge = 19 * openSize.factor
            for (distance, plays) in [(edge - 1, true), (edge + 1, false)] {
                let before = island.media.count
                await island.pointer.click(CGPoint(x: button.midX + distance, y: button.midY))
                #expect((island.media.count > before) == plays, "\(distance) pt from the middle")
            }
        }
    }
}
