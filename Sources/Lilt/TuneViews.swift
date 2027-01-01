import LiltCore
import SwiftUI

/// The tune of a turn as a picture, at one moment. Every call hangs at the height of its note, as far along as
/// it sounds. It lights up when it does, and Pip hops from one to the next.
struct TunePicture {
    let tune: AgentTune
    let tint: ActivityColor
    /// Seconds since the first note.
    let time: TimeInterval
    /// Points for one point at the Standard size.
    let unit: CGFloat
    /// Nothing travels: the calls light up, and Pip dances where it always is.
    var isStill = false

    /// Where Pip lands, and when.
    private struct Stop {
        let time: TimeInterval
        let point: CGPoint
        let isFailed: Bool
    }

    func draw(in canvas: GraphicsContext, size: CGSize) {
        let width = barWidth(in: size)
        let places = tune.bars.map { place(of: $0, width: width, in: size) }, home = homePlace(in: size)
        light(tune.bars, at: places, home: home, in: canvas, size: size)
        for (bar, place) in zip(tune.bars, places) { draw(bar, at: place, home: home, in: canvas, size: size) }
        if tune.ending != .stopped { drawHome(home, in: canvas) }
        guard !isStill else { return }
        for isHelper in [true, false] {
            var stops = zip(tune.bars, places).filter { $0.0.isHelper == isHelper }.map { Stop(time: $0.start, point: CGPoint(x: $1.midX, y: $1.minY), isFailed: $0.isFailed) }
            guard !stops.isEmpty else { continue }
            if tune.ending != .stopped { stops.append(Stop(time: tune.home, point: CGPoint(x: home.midX - (isHelper ? 18 * unit : 0), y: isHelper ? home.maxY : home.minY), isFailed: tune.ending == .failed)) }
            drawPip(on: stops, isHelper: isHelper, in: canvas)
        }
    }

    // MARK: - Calls

    private func across(_ time: TimeInterval, in size: CGSize) -> CGFloat {
        // In the last bars of a turn, what came before them lies left of the first note.
        let first = min(0, tune.bars.first?.start ?? 0), left = 24 * unit, right = size.width - 26 * unit
        return left + (right - left) * (time - first) / max(0.1, tune.home - first)
    }

    /// Bars fill about half of the space that the two closest notes leave.
    private func barWidth(in size: CGSize) -> CGFloat {
        let places = tune.bars.map { across($0.start, in: size) }.sorted()
        let closest = zip(places.dropFirst(), places).map { $0 - $1 }.filter { $0 > unit }.min() ?? .infinity
        return min(7 * unit, max(2.6 * unit, 0.52 * closest))
    }

    private func place(of bar: AgentTune.Bar, width: CGFloat, in size: CGSize) -> CGRect {
        let length = (10 + 20 * bar.weight) * unit, low = size.height - 25 * unit, high = size.height * 0.49
        return CGRect(x: across(bar.start, in: size) - width / 2, y: low + (high - low) * bar.height - length / 2, width: width, height: length)
    }

    private func homePlace(in size: CGSize) -> CGRect {
        CGRect(x: size.width - 29.5 * unit, y: size.height - 47 * unit, width: 7 * unit, height: 34 * unit)
    }

    /// Every note throws a little light on the card, and home fills it.
    private func light(_ bars: [AgentTune.Bar], at places: [CGRect], home: CGRect, in canvas: GraphicsContext, size: CGSize) {
        func pool(_ color: Color, at place: CGRect, radius: CGFloat, strength: Double) {
            guard strength > 0.005 else { return }
            let center = CGPoint(x: place.midX, y: place.midY)
            canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(Gradient(colors: [color.opacity(strength), color.opacity(0)]), center: center, startRadius: 0, endRadius: radius))
        }
        for (bar, place) in zip(bars, places) where bar.start <= time {
            pool(bar.isFailed ? LiltStyle.warning : bar.work.color, at: place, radius: (50 + 40 * bar.weight) * unit, strength: 0.17 * exp(-2.2 * (time - bar.start)))
        }
        let age = time - tune.home
        if age >= 0, tune.ending == .done { pool(LiltStyle.accent(tint), at: home, radius: size.width * 0.62, strength: 0.24 * (1 - exp(-9 * age)) * exp(-0.8 * age)) }
    }

    /// A push that is over after a third of a second.
    private func pop(_ age: TimeInterval) -> Double { age < 0 ? 0 : exp(-7 * age) * cos(14 * age) }

    private func draw(_ bar: AgentTune.Bar, at place: CGRect, home: CGRect, in canvas: GraphicsContext, size: CGSize) {
        let age = time - bar.start
        // The last chord runs back through the whole turn, from home to its first call.
        let back = time - tune.home - Double((home.midX - place.midX) / size.width) * 0.5, isOver = back >= 0
        let color = bar.isFailed ? LiltStyle.warning : bar.work.color
        let light = age < 0 ? 0 : exp(-2.6 * age), echo = isOver && tune.ending == .done ? exp(-3 * back) : 0
        let fading = isOver && tune.ending != .done ? 0.42 : 0.82
        var place = place
        if !isStill {
            let grow = 0.34 * pop(age) + (tune.ending == .done ? 0.2 * pop(back) : 0)
            place = place.insetBy(dx: -place.width * grow * 0.6, dy: -place.height * grow * 0.5)
            // A failure shakes its head.
            if bar.isFailed, age >= 0 { place = place.offsetBy(dx: 1.6 * unit * exp(-6 * age) * sin(38 * age), dy: 0) }
        }
        let shape = Path(roundedRect: place, cornerRadius: place.width / 2)
        let glow = max(light, 0.7 * echo)
        if glow > 0.03 {
            var halo = canvas
            halo.addFilter(.blur(radius: 5 * unit))
            halo.fill(Path(roundedRect: place.insetBy(dx: -2.5 * unit, dy: -2 * unit), cornerRadius: place.width), with: .color(color.opacity(0.75 * glow)))
        }
        let opacity = age < 0 ? 0.26 : fading + (1 - fading) * max(light, echo)
        if bar.isHelper {
            // Another player: the same bar, open.
            canvas.fill(shape, with: .color(color.opacity(opacity * 0.3)))
            canvas.stroke(Path(roundedRect: place.insetBy(dx: 0.6 * unit, dy: 0.6 * unit), cornerRadius: place.width / 2), with: .color(color.opacity(opacity)), lineWidth: 1.2 * unit)
        } else {
            canvas.fill(shape, with: .color(color.opacity(opacity)))
        }
        if glow > 0.03 { canvas.fill(shape, with: .color(.white.opacity(0.55 * glow))) }
    }

    private func drawHome(_ place: CGRect, in canvas: GraphicsContext) {
        let age = time - tune.home, color = tune.ending == .done ? LiltStyle.accent(tint) : LiltStyle.secondary
        let place = isStill ? place : place.insetBy(dx: -place.width * 0.3 * pop(age), dy: 0)
        if age >= 0, tune.ending == .done {
            var halo = canvas
            halo.addFilter(.blur(radius: 9 * unit))
            halo.fill(Path(ellipseIn: place.insetBy(dx: -9 * unit, dy: -3 * unit)), with: .color(color.opacity(0.7 * exp(-1.1 * age))))
        }
        canvas.fill(Path(roundedRect: place, cornerRadius: place.width / 2), with: .color(color.opacity(age < 0 ? 0.2 : 0.95)))
    }

    // MARK: - Pip

    private static let entry = 0.42, trail = 14

    private func drawPip(on stops: [Stop], isHelper: Bool, in canvas: GraphicsContext) {
        let size = (isHelper ? 18 : 27) * unit
        guard time > stops[0].time - Self.entry else { return }
        // The way it came: dots that stay where they are and fade. While it stands, it stands on them.
        let step = 0.055, last = (time / step).rounded(.down)
        for index in 0..<Self.trail {
            let moment = (last - Double(index)) * step
            guard moment >= stops[0].time else { break }
            let point = position(at: moment, on: stops, size: size).point, radius = (isHelper ? 1.1 : 1.5) * unit
            let share = 1 - (time - moment) / (step * Double(Self.trail + 1))
            canvas.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - 0.42 * size - radius, width: 2 * radius, height: 2 * radius)),
                        with: .color(LiltStyle.accent(tint).opacity((isHelper ? 0.6 : 0.85) * share)))
        }
        let (point, pose) = position(at: time, on: stops, size: size)
        var canvas = canvas
        canvas.opacity = min(1, 2.5 * (1 - (stops[0].time - time) / Self.entry))
        canvas.translateBy(x: point.x - 0.42 * size, y: point.y + 0.5 * unit - 0.92 * size)
        canvas.scaleBy(x: size / 100, y: size / 100)
        PipDrawing(pose: pose, tint: isHelper ? tint.mixed(with: .white, by: 0.6) : tint, detail: false).draw(canvas)
    }

    /// Where Pip's feet are, and how it feels about it.
    private func position(at time: TimeInterval, on stops: [Stop], size: CGFloat) -> (point: CGPoint, pose: PipPose) {
        let first = stops[0]
        guard let index = stops.lastIndex(where: { $0.time <= time }) else {
            // It drops in just before the first note.
            var pose = PipPose(.dancing)
            let share = 1 - (first.time - time) / Self.entry
            pose.squash -= 0.08
            return (CGPoint(x: first.point.x, y: first.point.y - 44 * unit * (1 - share * share)), pose)
        }
        let stop = stops[index], next = index + 1 < stops.count ? stops[index + 1] : nil
        let age = time - stop.time, gap = (next?.time ?? .infinity) - stop.time, flight = min(gap, 0.44), launch = gap - flight
        var point = stop.point, pose = mood(at: stop, isLast: next == nil, gap: gap)
        if index > 0, age < 0.12 {
            var change = pose - mood(at: stops[index - 1], isLast: false, gap: gap)
            change.scale(by: 1 - age / 0.12)
            pose -= change
        }
        if let next, age > launch {
            let share = (age - launch) / flight, up = 4 * share * (1 - share)
            // As high as the time to the next note allows, and never out of the card.
            let height = max(3 * unit, min((8 + 12 * flight / 0.44) * unit, min(point.y, next.point.y) - 0.95 * size))
            point.x += (next.point.x - point.x) * share
            point.y += (next.point.y - point.y) * share - height * up
            pose.lean += 9 * sin(.pi * share)
            pose.squash -= 0.1 * up
        } else {
            // It lands softly, and keeps time while it waits.
            let wait = max(0, age - 0.3) / tune.beat
            pose.squash += 0.24 * exp(-10 * age) + (age > 0.3 && !stop.isFailed ? 0.05 * (0.5 - 0.5 * cos(2 * .pi * wait)) : 0)
            // Home: two small hops for joy.
            if next == nil, tune.ending == .done, age < 1.4 { point.y -= 9 * unit * abs(sin(.pi * age / 0.7)) * exp(-1.1 * age) }
        }
        return (point, pose)
    }

    private func mood(at stop: Stop, isLast: Bool, gap: TimeInterval) -> PipPose {
        if isLast { return PipPose(tune.ending == .done ? .celebrating : tune.ending == .failed ? .sleepy : .curious) }
        if stop.isFailed { return PipPose(.startled) }
        // A long wait: it looks where the next note will be.
        guard gap > 1.7 * tune.beat else { return PipPose(.dancing) }
        var pose = PipPose(.curious)
        (pose.lookX, pose.lookY) = (0.9, 0.1)
        return pose
    }
}

/// The picture of the tune that plays, in time with its sound.
struct TuneStage: View {
    let playback: AgentPlayback
    let scale: (Double) -> Double
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let isStill = motion?.reduceMotion == true
        Group {
            if isStill {
                TimelineView(.explicit(playback.changes.thenNever)) { picture(at: $0.date, isStill: true) }
            } else {
                TimelineView(.animation(minimumInterval: 1 / 60)) { picture(at: $0.date, isStill: false) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("This turn as a tune, \(playback.tune.bars.count) \(playback.tune.bars.count == 1 ? "note" : "notes")"))
    }

    private func picture(at date: Date, isStill: Bool) -> some View {
        let picture = TunePicture(tune: playback.tune, tint: playback.agent.agent.tint, time: playback.time(at: date), unit: scale(1), isStill: isStill)
        return Canvas { canvas, size in picture.draw(in: canvas, size: size) }
    }
}

extension AgentBoard {
    /// Pip is down on the notes of the tune, so its place on the open page is empty. With Reduce Motion it dances where it always is.
    func isPipAway(_ motion: MotionSystem?) -> Bool { playback != nil && motion?.reduceMotion != true }
}

/// Takes the place of what the agent did last while the turn plays.
struct TuneCurtain: ViewModifier {
    let playback: AgentPlayback?
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: openSize.scale(11), style: .continuous), motion = motion ?? MotionSystem()
        ZStack {
            content.opacity(playback == nil ? 1 : 0).allowsHitTesting(playback == nil).accessibilityHidden(playback != nil)
            if let playback {
                TuneStage(playback: playback, scale: { openSize.scale($0) })
                    .background { shape.fill(Color.white.opacity(0.055)).overlay { shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 1) } }
                    .clipShape(shape)
                    .id(playback.id)
                    .transition(.textReplace(motion))
            }
        }
        .animation(motion.reduceMotion ? nil : .easeOut(duration: 0.2), value: playback?.id)
    }
}

/// The turn once more on the closed island: its bars come in as their notes sound.
struct TuneWing: View {
    let playback: AgentPlayback?

    var body: some View {
        if let playback {
            TimelineView(.explicit(playback.changes.thenNever)) { AgentScore(steps: playback.score(at: $0.date), isLive: false, places: 8, height: 16) }
        }
    }
}

extension AgentPlayback {
    /// When something changes in it that needs no movement: each note, and home. The first is in the past, so there is always something to draw.
    var changes: [Date] {
        [.distantPast] + (startedAt.map { start in (tune.bars.map(\.start).filter { $0 >= 0 } + [tune.home, tune.home + 0.5]).map { start + $0 } } ?? [])
    }

    /// The calls heard so far, as the score draws them.
    func score(at date: Date) -> [AgentStep] {
        let time = time(at: date)
        return tune.bars.prefix { $0.start <= time }.map { AgentStep(id: $0.id, work: $0.work, outcome: $0.isFailed ? .failed : .done, weight: $0.weight) }
    }

    /// How Pip takes what it hears, and a number that changes with every note, for its hops. Home, its mood is the turn's own.
    func heard(at date: Date) -> (mood: CompanionMood?, beat: Int) {
        let time = time(at: date), bar = tune.bars.last { $0.start <= time }
        return (time >= tune.home ? nil : bar?.isFailed == true ? .startled : .dancing, bar.map { $0.id + 1 } ?? 0)
    }
}
