import Accelerate
import AppKit
import LiltCore

/// How a value of a layer gets where it should be.
enum LayerMove {
    case jump
    case ease(TimeInterval)
    case spring(response: Double, damping: Double, delay: TimeInterval = 0)

    /// Puts `value` into the layer. The window server draws the way there, from where the layer is on the screen now. A
    /// value that is already on its way there is left alone, but not one that plays something else before it ends there.
    @MainActor
    func set(_ layer: CALayer, _ key: String, to value: CGFloat) {
        let old = layer.value(forKeyPath: key) as? CGFloat ?? 0
        guard abs(old - value) > 0.0001 || layer.animation(forKey: key) is CAKeyframeAnimation else { return }
        let from = (layer.presentation() ?? layer).value(forKeyPath: key) as? CGFloat ?? old
        layer.setValue(value, forKeyPath: key)
        layer.removeAnimation(forKey: key)
        guard let move = animation(key) else { return }
        (move.fromValue, move.toValue) = (from, value)
        layer.add(move, forKey: key)
    }

    private func animation(_ key: String) -> CABasicAnimation? {
        switch self {
        case .jump:
            return nil
        case .ease(let duration):
            let ease = CABasicAnimation(keyPath: key)
            ease.duration = duration
            ease.timingFunction = CAMediaTimingFunction(name: .easeOut)
            return ease
        case .spring(let response, let damping, let delay):
            let spring = CASpringAnimation(keyPath: key)
            let pull = 2 * Double.pi / response
            (spring.mass, spring.stiffness, spring.damping) = (1, pull * pull, 2 * damping * pull)
            spring.duration = spring.settlingDuration
            spring.preferredFrameRateRange = FramePace.glide.range()
            if delay > 0 {
                spring.beginTime = CACurrentMediaTime() + delay
                spring.fillMode = .backwards
            }
            return spring
        }
    }
}

/// How far a song is in something, and how it goes on: `value` of the seconds from now.
struct Unfolding<Value> {
    /// How long it goes on, or nil when it stands still.
    var lasts: TimeInterval?
    var value: (TimeInterval) -> Value

    /// Looks at it so many times a second, but not at more than a thousand moments.
    func looks(perSecond: Double) -> [(time: TimeInterval, value: Value)] {
        guard let lasts, lasts > 0 else { return [(0, value(0))] }
        let count = min(1000, max(1, Int((lasts * perSecond).rounded(.up))))
        return (0...count).map { Double($0) / Double(count) * lasts }.map { ($0, value($0)) }
    }
}

extension CALayer {
    /// The window server plays the looks, and the layer ends as the last one says.
    @MainActor
    fileprivate func play(_ key: String, _ looks: [(time: TimeInterval, value: CGFloat)]) {
        guard let first = looks.first, let last = looks.last else { return }
        setValue(last.value, forKeyPath: key)
        removeAnimation(forKey: key)
        guard last.time > first.time else { return }
        let play = CAKeyframeAnimation(keyPath: key), length = last.time - first.time
        play.values = looks.map(\.value)
        play.keyTimes = looks.map { NSNumber(value: ($0.time - first.time) / length) }
        play.duration = length
        play.beginTime = CACurrentMediaTime() + first.time
        play.fillMode = .backwards
        play.preferredFrameRateRange = FramePace.light.range()
        add(play, forKey: key)
    }
}

/// How a line looks where it is.
struct LineLook: Equatable {
    /// Whose turn it is, and how many lines away the others are.
    enum Turn: Equatable {
        case past(Int), now, next(Int)
    }

    /// How bright the words are without the light.
    var dim: CGFloat
    /// How far out of focus, in points.
    var blur: CGFloat
    var scale: CGFloat
    /// The patch under the pointer.
    var patch: CGFloat

    /// What changes the look besides the song.
    struct Circumstances: Equatable {
        var isHovered = false
        var isPressed = false
        /// Somebody scrolls through the words.
        var isRead = false
        var reducesMotion = false
        var hasMoreContrast = false
    }

    init(_ turn: Turn, _ now: Circumstances) {
        var away = 0
        switch turn {
        case .now: dim = 0.42
        case .next(let lines): (dim, away) = (lines == 1 ? 0.42 : 0.34, lines)
        case .past(let lines): (dim, away) = (0.28, lines)
        }
        // Out of focus the further away, but legible as soon as somebody reads there.
        blur = min(2.6, 0.75 * CGFloat(away))
        if now.isRead { (dim, blur) = (0.6, 0) }
        if now.hasMoreContrast { (dim, blur) = (0.7, 0) }
        if now.isHovered { (dim, blur) = (0.85, 0) }
        scale = turn == .now ? 1 : 0.95
        if now.isPressed { scale *= 0.97 }
        if now.reducesMotion { (blur, scale) = (0, 1) }
        patch = now.isPressed ? 0.14 : now.isHovered ? 0.08 : 0
    }
}

/// One line of the song as layers. Every word is drawn once. The window server moves them and the light, so that Lilt
/// has nothing to do while a line is sung.
@MainActor
final class DrawnLine {
    /// Stands at the left end and in the middle of the line, or at the right end for Arabic and Hebrew.
    let root = CALayer()
    private let line: SetLine
    private let pixels: CGFloat
    /// How wide the light's edge is, how far a word rises as the light reaches it, and one point of the open size.
    private let edge: CGFloat, lift: CGFloat, point: CGFloat
    private let patch = CALayer()
    /// The words without the light, in focus and out of it, and with the light.
    private let plain = CALayer(), soft = CALayer(), bright = CALayer(), glows = CALayer()
    private struct Word {
        let set: SetLine.Word
        let area: CGRect
        let picture: CGImage?
        let plain = CALayer(), bright = CALayer(), glow = CALayer()
    }
    private var words: [Word] = []
    /// The light on each row.
    private var lights: [CAGradientLayer] = []
    private var blur: CGFloat = 0
    /// Room for the blur and the glow.
    private static let margin: CGFloat = 16

    init(_ line: SetLine, edge: CGFloat, lift: CGFloat, point: CGFloat, pixels: CGFloat) {
        (self.line, self.edge, self.lift, self.point, self.pixels) = (line, edge, lift, point, pixels)
        let area = CGRect(x: 0, y: 0, width: line.width, height: line.height)
        root.anchorPoint = CGPoint(x: line.isRightToLeft ? 1 : 0, y: 0.5)
        root.bounds = area
        root.position.x = line.isRightToLeft ? line.width : 0
        patch.frame = area.insetBy(dx: -8 * point, dy: -3 * point)
        patch.cornerRadius = 8 * point
        patch.cornerCurve = .continuous
        patch.backgroundColor = CGColor(gray: 1, alpha: 1)
        patch.opacity = 0
        soft.frame = area.insetBy(dx: -Self.margin, dy: -Self.margin)
        soft.opacity = 0
        // Words do not lie over each other, so each can fade by itself, which costs the window server less.
        for part in [root, plain, bright, glows] { part.allowsGroupOpacity = false }
        bright.opacity = 0
        for part in [plain, bright, glows] { part.frame = area }
        for part in [patch, soft, glows, plain, bright] { root.addSublayer(part) }

        let rows = line.rows.map { row in
            let holder = CALayer(), light = CAGradientLayer(), room = 2 * (row.width + edge)
            holder.frame = area
            holder.allowsGroupOpacity = false
            // White up to its middle, and the edge there falls as smoothly as a word lights up.
            let half = edge / room / 2
            light.colors = [1, 1, 0.84, 0.5, 0.16, 0].map { CGColor(gray: 0, alpha: $0) }
            light.locations = [0, 0.5 - half, 0.5 - half / 2, 0.5, 0.5 + half / 2, 0.5 + half].map { NSNumber(value: Double($0)) }
            (light.startPoint, light.endPoint) = (CGPoint(x: line.isRightToLeft ? 1 : 0, y: 0.5), CGPoint(x: line.isRightToLeft ? 0 : 1, y: 0.5))
            light.bounds = CGRect(x: 0, y: 0, width: room, height: line.height + 20)
            light.position.y = line.height / 2
            holder.mask = light
            bright.addSublayer(holder)
            lights.append(light)
            return holder
        }
        for set in line.words {
            let x = floor(set.x * pixels) / pixels
            let area = CGRect(x: x, y: line.height - CGFloat(set.row + 1) * line.rowHeight, width: ceil(set.width + 3), height: line.rowHeight)
            let picture = Self.context(area.size, pixels: pixels).flatMap { context in
                context.textPosition = CGPoint(x: set.x - x, y: line.rowHeight - line.font.ascender)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: set.text, attributes: [.font: line.font, .foregroundColor: NSColor.white])), context)
                return context.makeImage()
            }
            let word = Word(set: set, area: area, picture: picture)
            for part in [word.plain, word.bright] { (part.frame, part.contents) = (area, picture) }
            word.glow.frame = area.insetBy(dx: -Self.margin, dy: -Self.margin)
            word.glow.opacity = 0
            plain.addSublayer(word.plain)
            rows[set.row].addSublayer(word.bright)
            glows.addSublayer(word.glow)
            words.append(word)
        }
    }

    // MARK: - Look

    func show(_ look: LineLook, _ move: LayerMove) {
        let isAtOnce = if case .jump = move { true } else { false }
        if look.blur > 0, look.blur != blur {
            let picture = blurred(by: look.blur * point, words.compactMap { word in word.picture.map { ($0, word.area) } }, size: root.bounds.size)
            if blur > 0, !isAtOnce {
                let change = CABasicAnimation(keyPath: "contents")
                (change.fromValue, change.toValue, change.duration) = (soft.contents, picture, 0.45)
                soft.add(change, forKey: "contents")
            }
            soft.contents = picture
        }
        blur = look.blur
        move.set(plain, "opacity", to: look.blur > 0 ? 0 : look.dim)
        move.set(soft, "opacity", to: look.blur > 0 ? look.dim : 0)
        move.set(patch, "opacity", to: look.patch)
        (isAtOnce ? move : .spring(response: 0.5, damping: 0.86)).set(root, "transform.scale", to: look.scale)
    }

    // MARK: - Light

    /// Takes the light away, and the words sink back.
    func darken(_ move: LayerMove) {
        move.set(bright, "opacity", to: 0)
        for word in words {
            for part in [word.plain, word.bright] { move.set(part, "transform.translation.y", to: 0) }
            move.set(word.glow, "opacity", to: 0)
        }
    }

    /// `lit` is the share of the line that has the light.
    func light(_ lit: Unfolding<Double>, _ move: LayerMove) {
        // Half way through the line it fades in, or it would be there at once.
        (lit.value(0) > 0.02 ? move : .jump).set(bright, "opacity", to: 1)
        let looks = lit.looks(perSecond: 24).map { (time: $0.time, front: line.front(lit: $0.value, edge: edge)) }
        for (row, light) in zip(line.rows, lights) {
            light.play("position.x", looks.map { look in
                // Not past either end: beyond its edges the light is dark, and the row has to stay lit.
                let into = min(row.width + edge / 2, max(-edge / 2, look.front - row.start))
                return (look.time, row.x + (line.isRightToLeft ? row.width - into : into))
            })
        }
        guard lift > 0 else { return }
        for word in words {
            let reached = looks.map { (time: $0.time, value: SetLine.reached(word.set, front: $0.front, edge: edge)) }
            // Only while something happens to this word.
            let from = max(0, (reached.firstIndex { $0.value > 0 } ?? reached.count - 1) - 1)
            let to = max(from, reached.firstIndex { $0.value >= 1 } ?? reached.count - 1)
            let mine = reached[from...to]
            if mine.count > 1, word.glow.contents == nil { word.glow.contents = word.picture.flatMap { blurred(by: 4.5, [($0, CGRect(origin: .zero, size: word.area.size))], size: word.area.size) } }
            for part in [word.plain, word.bright] { part.play("transform.translation.y", mine.map { ($0.time, lift * $0.value) }) }
            word.glow.play("opacity", mine.map { ($0.time, 0.6 * 4 * $0.value * (1 - $0.value)) })
        }
    }

    // MARK: - Pictures

    private static func context(_ size: CGSize, pixels: CGFloat) -> CGContext? {
        let context = CGContext(data: nil, width: Int(ceil(size.width * pixels)), height: Int(ceil(size.height * pixels)), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.scaleBy(x: pixels, y: pixels)
        return context
    }

    /// The pictures in an area of this size, out of focus, with the margin around them.
    private func blurred(by radius: CGFloat, _ pictures: [(CGImage, CGRect)], size: CGSize) -> CGImage? {
        let size = CGSize(width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
        guard let sharp = Self.context(size, pixels: pixels), let soft = Self.context(size, pixels: pixels), let from = sharp.data, let to = soft.data else { return nil }
        for (picture, area) in pictures { sharp.draw(picture, in: area.offsetBy(dx: Self.margin, dy: Self.margin)) }
        var source = vImage_Buffer(data: from, height: vImagePixelCount(sharp.height), width: vImagePixelCount(sharp.width), rowBytes: sharp.bytesPerRow)
        var target = vImage_Buffer(data: to, height: source.height, width: source.width, rowBytes: soft.bytesPerRow)
        // A tent this wide spreads as far as the bell curve of that radius.
        let reach = UInt32((radius * pixels * 6.0.squareRoot()).rounded()) | 1
        vImageTentConvolve_ARGB8888(&source, &target, nil, 0, 0, reach, reach, nil, vImage_Flags(kvImageEdgeExtend))
        return soft.makeImage()
    }
}

/// Three dots that say how long nobody sings.
@MainActor
final class DrawnRest {
    let root = CALayer()
    private let dots = (0..<3).map { _ in CALayer() }

    init(point: CGFloat) {
        let size = 9 * point, gap = 6 * point
        root.bounds = CGRect(x: 0, y: 0, width: 3 * size + 2 * gap, height: 18 * point)
        root.allowsGroupOpacity = false
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index) * (size + gap), y: (root.bounds.height - size) / 2, width: size, height: size)
            dot.cornerRadius = size / 2
            dot.backgroundColor = CGColor(gray: 1, alpha: 1)
            root.addSublayer(dot)
        }
    }

    func show(_ dots: Unfolding<RestDots>, reducesMotion: Bool) {
        let looks = dots.looks(perSecond: 15)
        for (index, dot) in self.dots.enumerated() { dot.play("opacity", looks.map { ($0.time, 0.26 + 0.74 * $0.value.fills[index]) }) }
        guard !reducesMotion else { return }
        root.play("transform.scale", looks.map { ($0.time, $0.value.scale) })
        root.play("opacity", looks.map { ($0.time, $0.value.opacity) })
    }
}
