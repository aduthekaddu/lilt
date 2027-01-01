import Accelerate
import AppKit
import LiltCore
import SwiftUI

/// The colours of the cover as a slow light behind the words. The notch above stays black.
struct CoverLight: NSViewRepresentable {
    let cover: NSImage?
    /// Names the cover, so that it is blurred once.
    let id: String?
    let isPlaying: Bool
    @Environment(\.islandMotion) private var motion

    func makeNSView(context: Context) -> CoverLightView { CoverLightView() }

    func updateNSView(_ view: CoverLightView, context: Context) {
        view.show(cover, id: id, drifts: isPlaying && motion?.reduceMotion != true)
    }
}

/// Two copies of the blurred cover turn against each other. The window server turns them, 15 times a second, which is
/// more than something without edges needs.
final class CoverLightView: SeenView {
    private let copies = [CALayer(), CALayer()]
    private let fade = CAGradientLayer()
    private var id: String?
    private var drifts = false
    /// Seconds for one turn of each copy.
    private static let turns = [46.0, -64.0]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for copy in copies {
            copy.contentsGravity = .resizeAspectFill
            copy.magnificationFilter = .linear
            layer?.addSublayer(copy)
        }
        // From the bottom up. Black where the player's buttons are, and never bright enough to fight the words.
        fade.colors = [1, 0.8, 0.34, 0].map { CGColor(gray: 0, alpha: $0) }
        fade.locations = [0, 0.3, 0.68, 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ cover: NSImage?, id: String?, drifts: Bool) {
        // A picture that is still on its way has no name yet.
        let id = cover == nil ? nil : id
        if id != self.id {
            self.id = id
            let light = cover.flatMap(Self.light)
            for (index, copy) in copies.enumerated() {
                let change = CABasicAnimation(keyPath: "contents")
                change.duration = 0.9
                if copy.contents != nil, light != nil { copy.add(change, forKey: "contents") }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                copy.contents = light?.image
                copy.opacity = Float((light?.strength ?? 0) * (index == 0 ? 1 : 0.55))
                CATransaction.commit()
            }
        }
        guard drifts != self.drifts else { return }
        self.drifts = drifts
        drift()
    }

    override func seenChanged() { drift() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Large enough to fill the corners at any angle, from a middle that is a little beside the page.
        let side = hypot(bounds.width, bounds.height) * 1.3
        for (index, copy) in copies.enumerated() {
            copy.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            copy.position = CGPoint(x: bounds.midX + (index == 0 ? -0.09 : 0.12) * bounds.width, y: bounds.midY - 0.1 * bounds.height)
        }
        fade.frame = bounds
        CATransaction.commit()
    }

    /// Turns while somebody can see it and the song plays. Otherwise it stands where it is.
    private func drift() {
        for (copy, turn) in zip(copies, Self.turns) {
            let angle = (copy.presentation() ?? copy).value(forKeyPath: "transform.rotation.z") as? Double ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            copy.setValue(angle, forKeyPath: "transform.rotation.z")
            CATransaction.commit()
            copy.removeAnimation(forKey: "drift")
            guard drifts, isSeen, !ProcessInfo.processInfo.isLowPowerModeEnabled else { continue }
            let animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = angle
            animation.toValue = angle + (turn < 0 ? -2 : 2) * Double.pi
            animation.duration = abs(turn)
            animation.repeatCount = .infinity
            animation.preferredFrameRateRange = FramePace.trace.range()
            copy.add(animation, forKey: "drift")
        }
    }

    /// The cover without any edges, a little more colourful, and how strongly it may shine: a white cover less than a
    /// dark one, or the words would not stand out from it.
    static func light(of cover: NSImage) -> (image: CGImage, strength: Double)? {
        let side = 64
        guard let source = cover.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var sum = 0.0, colour = 0.0
        for pixel in stride(from: 0, to: side * side * 4, by: 4) {
            let (r, g, b) = (Double(bytes[pixel]), Double(bytes[pixel + 1]), Double(bytes[pixel + 2]))
            let grey = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sum += grey / 255
            colour += (max(r, g, b) - min(r, g, b)) / 255
            for (channel, value) in [r, g, b].enumerated() { bytes[pixel + channel] = UInt8(min(255, max(0, grey + (value - grey) * 1.45))) }
        }
        var picture = vImage_Buffer(data: data, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side * 4)
        let copy = UnsafeMutableRawPointer.allocate(byteCount: side * side * 4, alignment: 16)
        defer { copy.deallocate() }
        for _ in 0..<2 {
            copy.copyMemory(from: data, byteCount: side * side * 4)
            var before = vImage_Buffer(data: copy, height: picture.height, width: picture.width, rowBytes: side * 4)
            vImageTentConvolve_ARGB8888(&before, &picture, nil, 0, 0, 23, 23, nil, vImage_Flags(kvImageEdgeExtend))
        }
        let brightness = sum / Double(side * side), vivid = min(1, colour / Double(side * side) / 0.15)
        // Without any colour it would only be fog.
        return context.makeImage().map { ($0, min(0.55, 0.22 / max(0.05, brightness)) * (0.45 + 0.55 * vivid)) }
    }
}
