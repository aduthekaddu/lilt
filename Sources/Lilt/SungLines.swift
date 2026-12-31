import AppKit
import LiltCore
import SwiftUI

/// The lines of the song, with the one that is sung in focus. They move one after the other, each on its own spring, so
/// the page follows the song like a cloth that is pulled at its upper edge.
struct SungLines: View {
    let content: NowPlayingContent
    let lyrics: SyncedLyrics
    /// When the last line had its turn. A sleep may end a moment early, and the line is due all the same.
    @LocalState private var turn = Date.distantPast
    @Environment(\.renderMeter) private var meter
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let _ = meter?.clockTick()
        GeometryReader { room in
            LineStack(content: content, lyrics: lyrics, set: LineSetter.set(lyrics, width: room.size.width, openSize: openSize),
                      moment: lyrics.moment(of: content, at: max(turn, Date())), room: room.size.height)
        }
        // Not a `TimelineView`: once its last moment has passed, SwiftUI draws every frame until something else changes.
        // Many songs go on for a while after their last line.
        .task(id: content) {
            for date in lyrics.turns(of: content) where date > Date() {
                do { try await Task.sleep(for: .seconds(date.timeIntervalSinceNow), tolerance: .milliseconds(5)) } catch { return }
                turn = date
            }
        }
    }
}

/// Decides where the lines stand, and takes the clicks on them. `LinesView` draws them.
private struct LineStack: View {
    /// Who says where the words stand. The song has them back a moment after the user did something with them.
    private enum Hold: Equatable {
        case song
        /// The user scrolled this far, to read ahead or back.
        case reader(CGFloat)
        /// They chose this line, and the player is on its way there.
        case choice(Int)
    }

    let content: NowPlayingContent
    let lyrics: SyncedLyrics
    let set: LineSetter.Set
    let moment: LyricsStage.Moment
    let room: CGFloat
    @LocalState private var hold = Hold.song
    /// Where the pointer is, from the upper edge. Not a state: a move along a line changes nothing.
    @LocalState private var pointer = Pointer()
    @LocalState private var hovered: Int?
    @LocalState private var pressed: Int?
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.colorSchemeContrast) private var contrast

    private final class Pointer { var height: CGFloat? }

    /// Where the line in focus stands. More of what comes shows than of what was.
    private var place: CGFloat { openSize.scale(38) }
    private var isRead: Bool { if case .reader = hold { true } else { false } }

    /// How far down the song the place is.
    private var shift: CGFloat {
        switch hold {
        case .song: set.stage.focus(at: moment)
        case .reader(let far): far
        case .choice(let index): set.stage.top(of: index, at: moment)
        }
    }

    private func top(_ index: Int) -> CGFloat { set.stage.top(of: index, at: moment) - shift + place }

    /// The line at this height, and half of the gaps beside it. One area for all of them: a button for each would be
    /// laid out again with every turn.
    private func line(at height: CGFloat?) -> Int? {
        guard let height else { return nil }
        let reach = set.stage.gap / 2
        return set.lines.indices.first { set.lines[$0].height > 0 && (top($0) - reach ..< top($0) + set.lines[$0].height + reach).contains(height) }
    }

    private func go(to index: Int) {
        hold = .choice(index)
        actions?.media(.seek(lyrics.lines[index].time))
    }

    var body: some View {
        let shift = shift
        ZStack(alignment: .topLeading) {
            DrawnLines(scene: .init(content: content, lyrics: lyrics, set: set, moment: moment, shift: shift - place, isRead: isRead, hovered: hovered, pressed: pressed,
                                    reducesMotion: motion?.reduceMotion == true, hasMoreContrast: contrast == .increased, point: openSize.scale(1)))
                // What glows, swells or is under the pointer reaches past the words.
                .padding(.horizontal, -LinesView.margin)
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let place) = phase { pointer.height = place.y } else { pointer.height = nil }
                    point()
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { pressed = Self.isClick($0) ? line(at: $0.startLocation.y) : nil }
                    .onEnded { click in
                        pressed = nil
                        if Self.isClick(click), let index = line(at: click.startLocation.y) { go(to: index) }
                    })
                .accessibilityRepresentation { spoken }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay { ScrollReader(place: shift, end: set.stage.end) { hold = .reader($0) } }
        .task(id: hold) {
            guard hold != .song else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            hold = .song
        }
        .onChange(of: moment) { if !isRead { hold = .song } }
        // The lines moved on under a pointer that stands still.
        .onChange(of: shift) { point() }
        .accessibilityScrollAction { edge in
            guard edge == .top || edge == .bottom else { return }
            hold = .reader(min(set.stage.end, max(0, shift + (edge == .bottom ? 0.7 : -0.7) * room)))
        }
    }

    /// The hand did not go on to somewhere else.
    private static func isClick(_ drag: DragGesture.Value) -> Bool { hypot(drag.translation.width, drag.translation.height) < 8 }

    private func point() {
        let index = line(at: pointer.height)
        if index != hovered { hovered = index }
    }

    /// Every line of the song as a button, for VoiceOver, and the dots. Made only when something asks for it.
    private var spoken: some View {
        ZStack(alignment: .topLeading) {
            ForEach(set.lines.indices.filter { set.lines[$0].height > 0 }, id: \.self) { index in
                Button(lyrics.lines[index].text) { go(to: index) }
                    .frame(maxWidth: .infinity, minHeight: set.lines[index].height, maxHeight: set.lines[index].height)
                    .accessibilityHint(Text("Plays from here"))
                    .accessibilityAddTraits(index == moment.line ? .isSelected : [])
                    .offset(y: top(index))
            }
            if moment.isResting {
                Text("Music").frame(height: openSize.scale(18)).offset(y: set.stage.dotsTop(at: moment) - shift + place)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct DrawnLines: NSViewRepresentable {
    let scene: LinesView.Scene

    func makeNSView(context: Context) -> LinesView { LinesView() }
    func updateNSView(_ view: LinesView, context: Context) { view.show(scene) }
}

/// Draws the lines and the dots. It works only when something begins: a line's turn, a rest, a click. The window server
/// does all the moving in between.
final class LinesView: NSView {
    struct Scene {
        var content: NowPlayingContent
        var lyrics: SyncedLyrics
        var set: LineSetter.Set
        var moment: LyricsStage.Moment
        /// How far down the song the upper edge is.
        var shift: CGFloat
        /// Somebody scrolls, and the lines stay under their fingers.
        var isRead: Bool
        var hovered: Int?
        var pressed: Int?
        var reducesMotion: Bool
        var hasMoreContrast: Bool
        /// One point of the open size.
        var point: CGFloat
    }

    /// Where the song is, as far as the light can tell. Two reports of a song that just plays on are the same.
    private struct Clock: Equatable {
        var index: Int?
        var isPlaying: Bool
        var rate: Double
        /// When the song was at its beginning, or where it stands.
        var start: TimeInterval

        init(_ scene: Scene, _ index: Int?) {
            self.index = index
            isPlaying = scene.content.isPlaying && scene.content.rate > 0
            rate = scene.content.rate
            start = isPlaying ? scene.content.elapsedAnchor.timeIntervalSinceReferenceDate - scene.content.elapsed / rate : scene.content.elapsed
        }

        func isAsGood(as other: Clock?) -> Bool {
            guard let other else { return false }
            return index == other.index && isPlaying == other.isPlaying && rate == other.rate && abs(start - other.start) < 0.05
        }
    }

    static let margin: CGFloat = 20
    private var scene: Scene?
    private(set) var lines: [Int: DrawnLine] = [:]
    private var rest: (moment: LyricsStage.Moment, drawn: DrawnRest)?
    private var lit: Clock?, rested: Clock?
    private let fade = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // From the bottom up.
        fade.colors = [0, 1, 1, 0].map { CGColor(gray: 0, alpha: $0) }
        fade.locations = [0, 0.34, 0.84, 1]
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The area over it is for the pointer and for VoiceOver.
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard fade.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        CATransaction.commit()
        startOver()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        startOver()
    }

    private func startOver() {
        guard let scene else { return }
        clear()
        show(scene)
    }

    private func clear() {
        lines.values.forEach { leave($0.root) }
        (rest?.drawn.root).map(leave)
        (lines, rest, lit, rested) = ([:], nil, nil, nil)
    }

    func show(_ new: Scene) {
        let before = scene
        scene = new
        guard bounds.height > 0, let window, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let before, before.set != new.set || before.reducesMotion != new.reducesMotion { clear() }

        let isFirst = lines.isEmpty, first = new.moment.line ?? (new.moment.isResting ? -1 : 0)
        // A little more than what shows, for those on their way in and out.
        let spare = 90 * new.point, wanted = new.set.stage.lines(from: new.shift - spare, to: new.shift + bounds.height + spare, at: new.moment)
        for (index, line) in lines where !wanted.contains(index) {
            leave(line.root)
            lines[index] = nil
        }
        for index in wanted {
            let set = new.set.lines[index], isNow = index == new.moment.line
            let look = LineLook(isNow ? .now : index < first ? .past(first - index) : .next(index - first),
                                .init(isHovered: new.hovered == index, isPressed: new.pressed == index, isRead: new.isRead,
                                      reducesMotion: new.reducesMotion, hasMoreContrast: new.hasMoreContrast))
            let y = bounds.height - (new.set.stage.top(of: index, at: new.moment) - new.shift) - set.height / 2
            // The line before goes first and those after it follow, each a little later than the one above.
            let step = LayerMove.spring(response: 0.64, damping: 0.8, delay: 0.055 * Double(min(6, max(0, index - first + 1))))
            if let line = lines[index] {
                (new.isRead || new.reducesMotion ? .jump : step).set(line.root, "position.y", to: y)
                line.show(look, .ease(new.hovered != before?.hovered || new.pressed != before?.pressed ? 0.18 : 0.45))
                if index == lit?.index, !isNow { line.darken(.ease(0.5)) }
            } else {
                // Without the words' own moments the edge is wide, and says nothing about the voice.
                let isTimed = !new.lyrics.lines[index].cues.isEmpty, size = set.font.pointSize
                let line = DrawnLine(set, edge: size * (isTimed ? 0.9 : 2.4), lift: new.reducesMotion ? 0 : 1.6 * new.point, point: new.point, pixels: window.backingScaleFactor)
                line.root.position.x += Self.margin
                line.show(look, .jump)
                line.root.position.y = y - (isFirst && !new.reducesMotion ? 26 : 0)
                line.root.opacity = 0
                layer.addSublayer(line.root)
                lines[index] = line
                if isFirst, !new.reducesMotion { step.set(line.root, "position.y", to: y) }
                LayerMove.ease(0.3).set(line.root, "opacity", to: 1)
            }
        }
        shine(new)
        showRest(new)
    }

    private func shine(_ scene: Scene) {
        let index = scene.moment.line.flatMap { lines[$0] == nil ? nil : $0 }, clock = Clock(scene, index)
        guard !clock.isAsGood(as: lit) else { return }
        lit = clock
        guard let index, let line = lines[index] else { return }
        let position = scene.content.position(at: Date()), left = (scene.lyrics.light(of: index).upperBound - position) / max(0.01, clock.rate)
        let runs = clock.isPlaying && left > 0 && !scene.reducesMotion
        line.light(Unfolding(lasts: runs ? left : nil) { scene.reducesMotion ? 1 : scene.lyrics.lit(index, at: position + $0 * clock.rate) }, .ease(0.3))
    }

    private func showRest(_ scene: Scene) {
        if let rest, rest.moment != scene.moment || !scene.moment.isResting {
            leave(rest.drawn.root)
            (self.rest, rested) = (nil, nil)
        }
        guard scene.moment.isResting, let time = scene.lyrics.rest(at: scene.moment.line), let layer else { return }
        let drawn = rest?.drawn ?? DrawnRest(point: scene.point)
        if rest == nil {
            layer.addSublayer(drawn.root)
            rest = (scene.moment, drawn)
        }
        drawn.root.position = CGPoint(x: Self.margin + drawn.root.bounds.width / 2,
                                      y: bounds.height - (scene.set.stage.dotsTop(at: scene.moment) - scene.shift) - drawn.root.bounds.height / 2)
        let clock = Clock(scene, scene.moment.line)
        guard !clock.isAsGood(as: rested) else { return }
        rested = clock
        let position = scene.content.position(at: Date()), left = (time.upperBound - position) / max(0.01, clock.rate)
        drawn.show(Unfolding(lasts: clock.isPlaying ? left : nil) { RestDots(at: position + $0 * clock.rate, in: time) }, reducesMotion: scene.reducesMotion)
    }

    /// Fades a layer that is needed no more, and takes it out.
    private func leave(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        LayerMove.ease(0.25).set(layer, "opacity", to: 0)
        CATransaction.commit()
    }
}
