import LiltCore
import SwiftUI

/// The wings beside the notch. Each template draws into fixed-width wings so the island
/// never changes size while an activity updates.
struct CompactView: View {
    let activity: Activity
    let notch: NotchMetrics
    let wing: Double

    var body: some View {
        WingRow(notch: notch, wing: wing) {
            CompactLeading(activity: activity)
        } trailing: {
            CompactTrailing(activity: activity)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(ActivityText.title(activity)))
    }
}

struct WingRow<Leading: View, Trailing: View>: View {
    let notch: NotchMetrics
    let wing: Double
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading()
                .frame(width: max(0, wing - LiltStyle.wingPadding), alignment: .leading)
                .padding(.leading, LiltStyle.wingPadding)
            Spacer(minLength: notch.width)
            trailing()
                .frame(width: max(0, wing - LiltStyle.wingPadding), alignment: .trailing)
                .padding(.trailing, LiltStyle.wingPadding)
        }
        .frame(width: notch.width + 2 * wing, height: notch.height)
    }
}

struct CompactLeading: View {
    let activity: Activity
    @Environment(\.artwork) private var artwork

    var body: some View {
        switch activity.content {
        case .nowPlaying(let content):
            ArtworkThumb(image: artwork?.image(content.artworkID), size: 20, radius: 5)
        case .timer(let timer):
            // Ticks once a second, and only while a running timer is on screen.
            TimelineView(.periodic(from: .now, by: timer.isFinished || timer.pausedRemaining != nil ? 3600 : 1)) { context in
                ProgressRing(progress: timer.progress(at: context.date), color: LiltStyle.timer, lineWidth: 2.5)
            }
            .frame(width: 16, height: 16)
            .overlay(Image(systemName: timer.isFinished ? "checkmark" : "timer").font(.system(size: 7, weight: .bold)).foregroundStyle(LiltStyle.timer))
        case .battery(let battery):
            BatteryGlyph(battery: battery)
        case .shelf:
            Image(systemName: "tray.full.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LiltStyle.secondary)
        case .generic(let generic):
            Image(systemName: generic.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LiltStyle.accent(generic.accent))
                .symbolRenderingMode(.hierarchical)
        }
    }
}

struct CompactTrailing: View {
    let activity: Activity
    @Environment(\.artwork) private var artwork

    var body: some View {
        switch activity.content {
        case .nowPlaying(let content):
            VisualizerBars(isPlaying: content.isPlaying, color: artwork?.tint(content.artworkID) ?? LiltStyle.defaultAccent)
                .frame(width: 18, height: 14)
        case .timer(let timer):
            TimerText(timer: timer)
                .foregroundStyle(LiltStyle.timer)
        case .battery(let battery):
            Text("\(Int((battery.level * 100).rounded()))%")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(BatteryGlyph.color(for: battery))
        case .shelf(let shelf):
            Text("\(shelf.items.count)")
                .font(LiltStyle.monoDigits)
                .foregroundStyle(LiltStyle.secondary)
        case .generic(let generic):
            if let progress = generic.progress {
                ProgressRing(progress: progress, color: LiltStyle.accent(generic.accent), lineWidth: 2.5)
                    .frame(width: 16, height: 16)
            } else if let target = generic.countdownTo {
                Text(timerInterval: Date()...max(Date(), target), countsDown: true)
                    .font(LiltStyle.monoDigits)
                    .foregroundStyle(LiltStyle.accent(generic.accent))
            } else {
                Circle().fill(LiltStyle.accent(generic.accent)).frame(width: 6, height: 6)
            }
        }
    }
}

struct TimerText: View {
    let timer: TimerContent

    var body: some View {
        Group {
            if timer.isFinished {
                Text("Done")
            } else if let paused = timer.pausedRemaining {
                Text(Duration.seconds(paused), format: .time(pattern: paused >= 3600 ? .hourMinuteSecond : .minuteSecond))
            } else {
                Text(timerInterval: Date()...max(Date(), timer.endsAt), countsDown: true)
            }
        }
        .font(LiltStyle.monoDigits)
        .lineLimit(1)
    }
}

struct ProgressRing: View {
    let progress: Double
    let color: Color
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(LiltStyle.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.spring(response: 0.4, dampingFraction: 1), value: progress)
    }
}

struct BatteryGlyph: View {
    let battery: BatteryContent

    static func color(for battery: BatteryContent) -> Color {
        if battery.isCharging || battery.isPluggedIn { return LiltStyle.charging }
        if battery.isLowPowerMode { return LiltStyle.lowPower }
        return battery.level <= 0.2 ? LiltStyle.warning : LiltStyle.primary
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .stroke(LiltStyle.tertiary, lineWidth: 1.2)
                .frame(width: 24, height: 12)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Self.color(for: battery))
                .frame(width: max(2, 20 * battery.level), height: 8)
                .padding(.leading, 2)
            if battery.isCharging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8, weight: .black))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .frame(width: 24)
            }
        }
        .overlay(alignment: .trailing) {
            Capsule().fill(LiltStyle.tertiary).frame(width: 2, height: 4).offset(x: 3)
        }
    }
}

struct ArtworkThumb: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.28), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(LiltStyle.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

enum ActivityText {
    static func title(_ activity: Activity) -> String {
        switch activity.content {
        case .nowPlaying(let c): c.artist.isEmpty ? c.title : "\(c.title), \(c.artist)"
        case .timer(let t): t.isFinished ? "\(t.label) finished" : "\(t.label) timer"
        case .battery(let b): "Battery \(Int((b.level * 100).rounded())) percent\(b.isCharging ? ", charging" : "")"
        case .shelf(let s): "Shelf, \(s.items.count) \(s.items.count == 1 ? "item" : "items")"
        case .generic(let g): g.subtitle.map { "\(g.title), \($0)" } ?? g.title
        }
    }
}
