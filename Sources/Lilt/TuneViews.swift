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
        let places = tune.bars.map { place(of: $0, in: size) }, home = homePlace(in: size)
        for (bar, place) in zip(tune.bars, places) { draw(bar, at: place, home: home, in: canvas, size: size) }
        if tune.ending != .stopped { drawHome(home, in: canvas) }
        guard !isStill else { return }
        for isHelper in [true, false] {
            var stops = zip(tune.bars, places).filter { $0.0.isHelper == isHelper }.map { Stop(time: $0.start, point: CGPoint(x: $1.midX, y: $1.minY), isFailed: $0.isFailed) }
            guard !stops.isEmpty else { continue }
            if tune.ending != .stopped { stops.append(Stop(time: tune.home, point: CGPoint(x: home.midX - (isHelper ? 17 * unit : 0), y: isHelper ? home.maxY : home.minY), isFailed: tune.ending == .failed)) }
            drawPip(on: stops, isHelper: isHelper, in: canvas)
        }
    }

    // MARK: - Calls

    private func across(_ time: TimeInterval, in size: CGSize) -> CGFloat {
        // In the last bars of a turn, what came before them lies left of the first note.
        let first = min(0, tune.bars.first?.start ?? 0), left = 24 * unit, right = size.width - 26 * unit
        return left + (right - left) * (time - first) / max(0.1, tune.home - first)
    }

    private func place(of bar: AgentTune.Bar, in size: CGSize) -> CGRect {
        let width = (tune.bars.count > 36 ? 3.4 : tune.bars.count > 18 ? 4.2 : 5) * unit, length = (9 + 19 * bar.weight) * unit
        let low = size.height - 25 * unit, high = size.height * 0.52
        return CGRect(x: across(bar.start, in: size) - width / 2, y: low + (high - low) * bar.height - length / 2, width: width, height: length)
    }

    private func homePlace(in size: CGSize) -> CGRect {
        CGRect(x: size.width - 28.5 * unit, y: size.height - 47 * unit, width: 5 * unit, height: 34 * unit)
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

    private func drawPip(on stops: [Stop], isHelper: Bool, in canvas: GraphicsContext) {
        let size = (isHelper ? 17 : 24) * unit, first = stops[0], entry = 0.42
        guard time > first.time - entry else { return }
        var point = first.point, pose = PipPose(.dancing), opacity = 1.0
        if let index = stops.lastIndex(where: { $0.time <= time }) {
            let stop = stops[index], next = index + 1 < stops.count ? stops[index + 1] : nil
            let age = time - stop.time, gap = (next?.time ?? .infinity) - stop.time, flight = min(gap, 0.44), launch = gap - flight
            pose = mood(at: stop, isLast: next == nil, gap: gap)
            if index > 0, age < 0.12 {
                var change = pose - mood(at: stops[index - 1], isLast: false, gap: gap)
                change.scale(by: 1 - age / 0.12)
                pose -= change
            }
            point = stop.point
            if let next, age > launch {
                let share = (age - launch) / flight, up = 4 * share * (1 - share)
                point.x += (next.point.x - point.x) * share
                point.y += (next.point.y - point.y) * share - (7 + 11 * flight / 0.44) * unit * up
                pose.lean += 9 * sin(.pi * share)
                pose.squash -= 0.1 * up
            } else {
                // It lands softly, and keeps time while it waits.
                let wait = max(0, age - 0.3) / tune.beat
                pose.squash += 0.24 * exp(-10 * age) + (age > 0.3 && !stop.isFailed ? 0.05 * (0.5 - 0.5 * cos(2 * .pi * wait)) : 0)
                // Home: two small hops for joy.
                if next == nil, tune.ending == .done, age < 1.4 { point.y -= 9 * unit * abs(sin(.pi * age / 0.7)) * exp(-1.1 * age) }
            }
        } else {
            let share = 1 - (first.time - time) / entry
            point.y -= 44 * unit * (1 - share * share)
            pose.squash -= 0.08
            opacity = min(1, share * 2.5)
        }
        var canvas = canvas
        canvas.opacity = opacity
        canvas.translateBy(x: point.x - 0.42 * size, y: point.y + 0.5 * unit - 0.92 * size)
        canvas.scaleBy(x: size / 100, y: size / 100)
        PipDrawing(pose: pose, tint: isHelper ? tint.mixed(with: .white, by: 0.6) : tint, detail: false).draw(canvas)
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
                TimelineView(.explicit(playback.changes)) { picture(at: $0.date, isStill: true) }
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
}
