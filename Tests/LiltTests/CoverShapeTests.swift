import AppKit
import SwiftUI
import Testing
@testable import Lilt
import LiltCore

/// Artwork of any shape is drawn as the square its stage gives it. The picture fills that square
/// from its middle and is cut off at the edges. Nothing is drawn outside it, where the title is.
///
/// Each cover is rendered into a bitmap with room around it, and the painted pixels are read.
@MainActor
@Suite("Cover shape")
struct CoverShapeTests {
    /// The wings and the peek draw the compact cover, the open page the expanded one.
    @Test(arguments: Picture.allCases, MorphStage.allCases)
    func aRestingCoverFillsItsSquare(_ picture: Picture, _ stage: MorphStage) async throws {
        let artwork = ArtworkProvider()
        artwork.want("cover", holdPrevious: false)
        artwork.store(picture.image, for: "cover")
        let content = NowPlayingContent(title: "Title", artist: "Artist", isPlaying: true, duration: 10, elapsed: 0,
                                        elapsedAnchor: Date(), rate: 1, artworkID: "cover")
        let activity = Activity(id: "nowplaying", source: "nowplaying", priority: .active, content: .nowPlaying(content),
                                startedAt: Date())
        let cover = try await Painted(SharedElement(activity: activity, role: .artwork, stage: stage), artwork: artwork)
        cover.expectFilledSquare(stage == .expanded ? 56 : 20)
    }

    /// While the slot travels between stages, the cover is given every size between the two.
    @Test(arguments: Picture.allCases, [CGFloat(29), 47])
    func aCoverBetweenStagesFillsItsSquare(_ picture: Picture, _ side: CGFloat) async throws {
        try await Self.paint(CoverTurn(resting: .artwork("new")), picture, side: side).expectFilledSquare(side)
    }

    /// Both faces of a flip, before and after edge-on, turn exactly as square covers do.
    @Test(arguments: Picture.allCases, [50.0, 130])
    func aTurningCoverCoversWhatASquareOneDoes(_ picture: Picture, _ angle: Double) async throws {
        var turn = CoverTurn(resting: .artwork("old"))
        let outcome = turn.change(to: .artwork("new"), reduceMotion: false, flip: Self.flip, fadeDuration: 0.25, at: Date())
        try #require(outcome == .flip)
        let cover = try await Self.paint(turn, picture, angle: angle)
        let square = try await Self.paint(turn, .square, angle: angle)
        try #require(square.box.width < 50, "The card was not drawn turned.")
        #expect(cover.box == square.box)
        #expect(cover.red == 0, "The cover shows the ends of the picture, which the square cuts off.")
    }

    /// A running fade draws the card, the blend it started from and the face fading in, one over the other.
    @Test(arguments: Picture.allCases, [0.4, 1])
    func aFadingCoverFillsItsSquare(_ picture: Picture, _ progress: Double) async throws {
        let start = Date()
        var turn = CoverTurn(resting: .placeholder)
        // The second cover arrives while the first is giving way to the placeholder.
        for (face, delay) in [(ArtworkHold.Face.artwork("old"), 0), (.placeholder, 1), (.artwork("new"), 1.1)] {
            turn.change(to: face, reduceMotion: false, flip: Self.flip, fadeDuration: 0.25, at: start.addingTimeInterval(delay))
        }
        try #require(turn.under.contains { $0.face == .artwork("old") } && turn.under.contains { $0.face == .placeholder })
        try #require(turn.incoming == .artwork("new"))
        let cover = try await Self.paint(turn, picture, fade: progress)
        #expect(cover.box == Painted.centred(56))
        #expect(cover.red == 0, "The cover shows the ends of the picture, which the square cuts off.")
    }

    private static let flip = MotionSystem().spring(.flip)

    /// `turn` with both of its covers in the shape of `picture`, at one moment of its change.
    private static func paint(_ turn: CoverTurn, _ picture: Picture, angle: Double? = nil, fade: Double = 1,
                              side: CGFloat = 56) async throws -> Painted {
        let artwork = ArtworkProvider()
        artwork.store(picture.image, for: "old")
        artwork.store(picture.image, for: "new")
        var fades = turn.fadeTargets
        fades[turn.fadeChannel] += fade - 1
        return try await Painted(CoverTurnView(angle: angle ?? turn.angle, fade0: fades[0], fade1: fades[1], radius: 5, turn: turn)
            .frame(width: side, height: side), artwork: artwork)
    }
}

/// Artwork in the shapes players publish; a video's is 16:9. It is green, with a red margin at
/// both ends of its longer side. A square filled with it loses those ends, so red on screen means
/// the cover overflowed or was squeezed.
enum Picture: String, CaseIterable, CustomTestStringConvertible {
    case wide = "1280x720", tall = "500x1000", tiny = "40x40", square = "600x600"

    var testDescription: String { rawValue }

    var image: NSImage {
        let sides = rawValue.split(separator: "x").compactMap { Int($0) }
        let whole = CGRect(x: 0, y: 0, width: sides[0], height: sides[1])
        let context = CGContext(data: nil, width: sides[0], height: sides[1], bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(whole)
        // The green reaches a little past the square that is kept, so smoothing at the cut stays green.
        let excess = abs(whole.width - whole.height) * 0.45
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(whole.insetBy(dx: whole.width > whole.height ? excess : 0, dy: whole.height > whole.width ? excess : 0))
        return NSImage(cgImage: context.makeImage()!, size: whole.size)
    }
}

/// What a cover painted, centred in a canvas with room for it to overflow.
private struct Painted {
    /// The pixels the cover covers, in points. A shadow is fainter than the pixels counted.
    let box: CGRect
    /// How many pixels are painted, and how many of them show the red ends of a `Picture`.
    let count: Int
    let red: Int

    private static let canvas: CGFloat = 120
    private static let scale = 2

    static func centred(_ side: CGFloat) -> CGRect {
        CGRect(x: (canvas - side) / 2, y: (canvas - side) / 2, width: side, height: side)
    }

    @MainActor init(_ cover: some View, artwork: ArtworkProvider) async throws {
        let renderer = ImageRenderer(content: cover
            .environment(\.artwork, artwork)
            .environment(\.islandMotion, MotionSystem())
            .frame(width: Self.canvas, height: Self.canvas))
        renderer.scale = CGFloat(Self.scale)
        try await self.init(#require(renderer.cgImage))
    }

    /// Reads the pixels off the main actor: other tests in this process keep time on it.
    private init(_ image: CGImage) async throws {
        let side = image.width
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let context = try #require(CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var (left, top, right, bottom) = (side, side, 0, 0)
        var (count, red) = (0, 0)
        for at in stride(from: 0, to: bytes.count, by: 4) where bytes[at + 3] > 127 {
            let (x, y) = (at / 4 % side, at / 4 / side)
            count += 1
            if bytes[at] > 127 { red += 1 }
            (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x + 1), max(bottom, y + 1))
        }
        try #require(count > 0, "The cover painted nothing.")
        let unit = 1 / CGFloat(Self.scale)
        box = CGRect(x: CGFloat(left) * unit, y: CGFloat(top) * unit,
                     width: CGFloat(right - left) * unit, height: CGFloat(bottom - top) * unit)
        self.count = count
        self.red = red
    }

    /// The cover is a square of `side` points, painted all over but for its rounded corners.
    func expectFilledSquare(_ side: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(box == Self.centred(side), sourceLocation: sourceLocation)
        #expect(Double(count) > Double(side * side) * Double(Self.scale * Self.scale) * 0.94, sourceLocation: sourceLocation)
        #expect(red == 0, "The cover shows the ends of the picture, which the square cuts off.", sourceLocation: sourceLocation)
    }
}
