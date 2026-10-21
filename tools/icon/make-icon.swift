import AppKit

// Renders Lilt's app icon: a deep gradient squircle with the island hanging from the top and a
// soft arc of motion beneath it. usage: swift tools/icon/make-icon.swift <out.iconset>

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")

/// Reports a failure on stderr and exits non-zero, so a half-written iconset is never mistaken
/// for a finished one.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(message)\n".utf8))
    exit(1)
}

do {
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
} catch {
    fail("cannot create \(out.path): \(error.localizedDescription)")
}

func render(_ pixels: Int) -> Data? {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))

    // The squircle body, inset like Apple's icon grid.
    let inset = size * 0.1
    let body = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let radius = body.width * 0.225
    let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    NSGraphicsContext.current!.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = size * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.012)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.current!.restoreGraphicsState()

    shape.addClip()
    let background = NSGradient(colors: [
        NSColor(srgbRed: 0.16, green: 0.12, blue: 0.42, alpha: 1),
        NSColor(srgbRed: 0.42, green: 0.16, blue: 0.52, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.42, blue: 0.40, alpha: 1),
    ], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
    background.draw(in: body, angle: -60)

    // A soft arc of motion under the island.
    let arc = NSBezierPath()
    arc.move(to: CGPoint(x: body.minX + body.width * 0.18, y: body.minY + body.height * 0.34))
    arc.curve(to: CGPoint(x: body.maxX - body.width * 0.18, y: body.minY + body.height * 0.34),
              controlPoint1: CGPoint(x: body.minX + body.width * 0.36, y: body.minY + body.height * 0.12),
              controlPoint2: CGPoint(x: body.maxX - body.width * 0.36, y: body.minY + body.height * 0.12))
    arc.lineWidth = body.width * 0.035
    arc.lineCapStyle = .round
    NSColor.white.withAlphaComponent(0.55).setStroke()
    arc.stroke()

    // The island: a black capsule hanging from the top edge, with a glow.
    let islandWidth = body.width * 0.62
    let islandHeight = body.height * 0.2
    let island = CGRect(x: body.midX - islandWidth / 2, y: body.maxY - body.height * 0.12 - islandHeight,
                        width: islandWidth, height: islandHeight)
    NSGraphicsContext.current!.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(srgbRed: 1, green: 0.75, blue: 0.9, alpha: 0.7)
    glow.shadowBlurRadius = size * 0.05
    glow.set()
    NSColor.black.setFill()
    NSBezierPath(roundedRect: island, xRadius: islandHeight / 2, yRadius: islandHeight / 2).fill()
    NSGraphicsContext.current!.restoreGraphicsState()

    // Artwork dot and bars inside the island.
    let dot = island.height * 0.5
    let artwork = CGRect(x: island.minX + island.height * 0.3, y: island.midY - dot / 2, width: dot, height: dot)
    NSGradient(starting: NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1),
               ending: NSColor(srgbRed: 1, green: 0.3, blue: 0.55, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: artwork, xRadius: dot * 0.25, yRadius: dot * 0.25), angle: -45)
    let barWidth = island.height * 0.11
    let heights: [CGFloat] = [0.35, 0.6, 0.45, 0.28]
    for (i, h) in heights.enumerated() {
        let barHeight = island.height * h
        let x = island.maxX - island.height * 0.3 - CGFloat(heights.count - i) * barWidth * 1.8
        let bar = CGRect(x: x, y: island.midY - barHeight / 2, width: barWidth, height: barHeight)
        NSColor(srgbRed: 1, green: 0.55, blue: 0.4, alpha: 1).setFill()
        NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        guard let data = render(points * scale) else { fail("cannot render \(name)") }
        do {
            try data.write(to: out.appendingPathComponent(name))
        } catch {
            fail("cannot write \(name): \(error.localizedDescription)")
        }
    }
}
print(out.path)
