import AppKit
import LiltCore
import SwiftUI

/// Where the sound goes and how loud the Mac is, and below it the same for each app that plays. The figures come from
/// `MixerDesk`, which looks only while this page shows or an app is turned down.
struct MixerExpanded: View {
    @Environment(\.mixer) private var desk
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private static let top = 34.0, gap = 6.0, rows = 96.0
    /// Below this height a row is hard to hit.
    private static let most = 4

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let note = desk.flatMap(MixerNote.init) { note.transition(fade) } else { MixerOutputRow(desk: desk).transition(fade) }
            }
            .frame(height: openSize.scale(Self.top))
            .animation(.easeOut(duration: 0.2), value: desk.flatMap(MixerNote.init)?.title)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
                .frame(height: openSize.scale(Self.gap))
            apps.frame(height: openSize.scale(Self.rows))
        }
    }

    private var fade: AnyTransition { .islandFade(motion ?? MotionSystem()) }

    @ViewBuilder private var apps: some View {
        let all = desk?.ledger.apps ?? [], shown = Self.shown(all)
        if desk?.canMix == false {
            MixerWords(title: "Only the whole Mac", detail: "The volume of single apps needs macOS 14.2 or later.")
        } else if all.isEmpty {
            if desk?.hasLooked == true { MixerWords(title: "Nothing is playing", detail: "An app shows here as soon as it makes a sound.") }
        } else {
            VStack(spacing: 0) {
                ForEach(shown) { app in
                    MixerAppRow(app: app, desk: desk, crowd: shown.count)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                }
                if all.count > shown.count {
                    Text("\(all.count - shown.count) more")
                        .font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary)
                        .frame(maxHeight: .infinity)
                }
            }
            .animation(motion?.reduceMotion == true ? nil : .spring(response: 0.42, dampingFraction: 0.88), value: all.map(\.id))
        }
    }

    /// Those that play or are turned down come before those that fell silent. They keep their order otherwise.
    static func shown(_ apps: [MixerApp]) -> [MixerApp] {
        guard apps.count > most else { return apps }
        let first = apps.filter { $0.isPlaying || !$0.isUntouched } + apps.filter { !$0.isPlaying && $0.isUntouched }
        let kept = Set(first.prefix(most - 1).map(\.id))
        return apps.filter { kept.contains($0.id) }
    }
}

private struct MixerWords: View {
    let title: String
    let detail: String
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(spacing: openSize.scale(3)) {
            Text(title).font(.system(size: openSize.scale(13), weight: .semibold)).foregroundStyle(LiltStyle.primary)
            Text(detail).font(.system(size: openSize.scale(11.5), weight: .medium)).foregroundStyle(LiltStyle.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// What the user has to know before an app can be turned down. It stands in the place of the output for as long.
private struct MixerNote: View {
    let title: String
    let detail: String
    let symbol: String
    let opensSettings: Bool
    @Environment(\.islandOpenSize) private var openSize

    /// Nil when there is nothing to say.
    @MainActor init?(_ desk: MixerDesk) {
        if desk.isAsking {
            (title, detail, symbol, opensSettings) = ("macOS asks whether Lilt may hear other apps", "Lilt has to hear one to turn it down. It keeps nothing.", "ear", false)
        } else if desk.ledger.access == .refused {
            (title, detail, symbol, opensSettings) = ("Lilt hears nothing, so it can only mute", "Allow it in System Settings, and move the slider again.", "exclamationmark.triangle.fill", true)
        } else {
            return nil
        }
    }

    var body: some View {
        HStack(spacing: openSize.scale(10)) {
            Image(systemName: symbol).font(.system(size: openSize.scale(14), weight: .semibold))
                .foregroundStyle(opensSettings ? LiltStyle.timer : LiltStyle.primary)
                .frame(width: openSize.scale(MixerRow.icon))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: openSize.scale(1)) {
                Text(title).font(.system(size: openSize.scale(12.5), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                Text(detail).font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityElement(children: .combine)
            Spacer(minLength: openSize.scale(6))
            if opensSettings {
                Button("Settings", action: SoundLeave.openSettings).buttonStyle(PillButtonStyle())
                    .accessibilityLabel("Open System Settings")
            }
        }
    }
}

/// The measures that every row of the page has in common.
private enum MixerRow {
    static let icon = 24.0, name = 104.0, figure = 36.0, button = 24.0, gap = 10.0
}

private struct MixerOutputRow: View {
    let desk: MixerDesk?
    @LocalState private var hovering = false
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let output = desk?.output
        HStack(spacing: openSize.scale(MixerRow.gap)) {
            Button { actions?.showOutputMenu() } label: {
                HStack(spacing: openSize.scale(MixerRow.gap)) {
                    Image(systemName: output?.symbol ?? "speaker.wave.2.fill").font(.system(size: openSize.scale(14), weight: .semibold))
                        .frame(width: openSize.scale(MixerRow.icon))
                    HStack(spacing: openSize.scale(4)) {
                        Text(output?.name ?? "Output").font(.system(size: openSize.scale(12.5), weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: openSize.scale(8), weight: .bold)).foregroundStyle(LiltStyle.tertiary)
                    }
                    // Without a slider beside it there is room for the whole name.
                    .frame(width: output?.level == nil ? nil : openSize.scale(MixerRow.name), alignment: .leading)
                }
                .foregroundStyle(LiltStyle.primary)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background {
                RoundedRectangle(cornerRadius: openSize.scale(8), style: .continuous).fill(Color.white.opacity(hovering ? 0.09 : 0))
                    .padding(.horizontal, openSize.scale(-5)).padding(.vertical, openSize.scale(2))
            }
            .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
            .onHover { hovering = $0 }
            .help("Play through another device")
            .accessibilityLabel(Text("Audio output, \(output?.name ?? "unknown")"))
            if let output, let level = output.level {
                VolumeControls(name: "the Mac", level: level, isMuted: output.isMuted, set: { desk?.setOutputLevel($0) }, toggle: { desk?.toggleOutputMute() })
            } else {
                Spacer(minLength: 0)
                if output != nil {
                    Text("Has a volume of its own").font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary)
                }
            }
        }
    }
}

private struct MixerAppRow: View {
    let app: MixerApp
    let desk: MixerDesk?
    /// How many rows share the page. Fewer are larger.
    let crowd: Int
    @LocalState private var icon: NSImage?
    @Environment(\.islandOpenSize) private var openSize

    private var side: Double { crowd == 1 ? 30 : crowd == 2 ? 26 : crowd == 3 ? 22 : 19 }

    var body: some View {
        HStack(spacing: openSize.scale(MixerRow.gap)) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "app.dashed").resizable().scaledToFit().padding(openSize.scale(3)).foregroundStyle(LiltStyle.tertiary)
                }
            }
            .frame(width: openSize.scale(side), height: openSize.scale(side))
            .frame(width: openSize.scale(MixerRow.icon))
            .saturation(app.isMuted ? 0.15 : 1)
            .accessibilityHidden(true)
            Text(app.name).font(.system(size: openSize.scale(crowd == 1 ? 13 : 12.5), weight: .medium))
                .foregroundStyle(app.isPlaying ? LiltStyle.primary : LiltStyle.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: openSize.scale(MixerRow.name), alignment: .leading)
                .help(app.isPlaying ? app.name : "\(app.name) plays nothing now")
                .accessibilityHidden(true)
            VolumeControls(name: app.name, level: app.volume, isMuted: app.isMuted, meter: isHeard ? { desk?.peak(of: app.id) ?? 0 } : nil,
                           set: { desk?.setVolume($0, of: app.id) }, toggle: { desk?.toggleMute(of: app.id) })
        }
        .task(id: app.id) { icon = await FileIconCache.shared.icon(for: app.id) }
    }

    /// Lilt hears only an app that it has turned down. One at full volume it leaves alone, and so there is nothing to show.
    private var isHeard: Bool { desk?.ledger.access == .granted && app.isPlaying && !app.isMuted && !app.isUntouched && app.volume > 0 }
}

/// A slider, its figure and the button that mutes.
private struct VolumeControls: View {
    let name: String
    let level: Double
    let isMuted: Bool
    var meter: (() -> Float)?
    let set: (Double) -> Void
    let toggle: () -> Void
    @Environment(\.islandOpenSize) private var openSize

    private var percent: Int { Int((level * 100).rounded()) }
    private var isSilent: Bool { isMuted || percent == 0 }

    private var symbol: String {
        if isSilent { return "speaker.slash.fill" }
        return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: openSize.scale(MixerRow.gap)) {
            VolumeSlider(level: level, isMuted: isMuted, meter: meter, set: set)
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { level }, set: set), in: 0...1, step: 0.05) { Text("Volume of \(name)") }
                        .accessibilityValue(isMuted ? "Muted" : "\(percent) %")
                }
            Text("\(percent)%").font(.system(size: openSize.scale(11.5), weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(isSilent ? LiltStyle.tertiary : LiltStyle.secondary)
                .frame(width: openSize.scale(MixerRow.figure), alignment: .trailing)
                .accessibilityHidden(true)
            Button(action: toggle) { Image(systemName: symbol).modifier(SymbolChange()) }
                .buttonStyle(IslandButtonStyle(size: MixerRow.button, prominent: isSilent))
                .help(isSilent ? "Unmute" : "Mute")
                .accessibilityLabel(Text("Mute \(name)"))
                .accessibilityAddTraits(isSilent ? .isSelected : [])
        }
    }
}

/// A bar that is as long as the volume is high. The knob comes out under the pointer. While Lilt hears the app, the bar
/// shows how loud it is at the moment.
private struct VolumeSlider: View {
    let level: Double
    let isMuted: Bool
    let meter: (() -> Float)?
    let set: (Double) -> Void
    @LocalState private var held: Double?
    @LocalState private var isNear = false
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private var knob: CGFloat { openSize.scale(13) }

    var body: some View {
        let place = CGFloat(held ?? level), spring = (motion ?? MotionSystem()).spring(.micro), isOut = isNear || held != nil
        GeometryReader { proxy in
            let room = max(1, proxy.size.width - knob), filled = place <= 0 ? 0 : knob / 2 + room * place + (place >= 1 ? knob / 2 : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(LiltStyle.track)
                Capsule().fill(LiltStyle.primary.opacity(isMuted ? 0.28 : meter == nil ? 0.92 : 0.4))
                    .frame(width: filled)
                    .overlay(alignment: .leading) { if let meter { LevelMeter(read: meter).allowsHitTesting(false) } }
                Circle().fill(LiltStyle.primary)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .scaleEffect(held != nil ? 1.2 : isOut ? 1 : 0.2)
                    .opacity(isOut ? 1 : 0)
                    .offset(x: room * place)
                    .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: isOut)
                    .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: held != nil)
            }
            .animation(held != nil || motion?.reduceMotion == true ? nil : .spring(response: 0.32, dampingFraction: 0.9), value: level)
            .frame(height: openSize.scale(6))
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { isNear = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let next = Self.caught((value.location.x - knob / 2) / room)
                    guard next != held else { return }
                    // The ends can be felt, so that full volume is found without looking.
                    if next == 0 || next == 1 { actions?.tick() }
                    held = next
                    set(next)
                }
                .onEnded { _ in held = nil })
        }
        .frame(maxHeight: openSize.scale(28))
    }

    /// The ends catch a finger that is close.
    static func caught(_ place: Double) -> Double { place < 0.02 ? 0 : place > 0.98 ? 1 : place }
}

/// How loud an app is now, drawn in the filled part of its slider. It reads the level for each picture while it can be
/// seen, and sets one layer.
private struct LevelMeter: NSViewRepresentable {
    let read: () -> Float

    func makeNSView(context: Context) -> LevelMeterView { LevelMeterView() }
    func updateNSView(_ view: LevelMeterView, context: Context) { view.read = read }
}

final class LevelMeterView: SeenView {
    var read: () -> Float = { 0 }
    private let bar = CALayer()
    private var link: CADisplayLink?
    private var level = 0.0
    private var last: CFTimeInterval?
    var isTicking: Bool { link != nil }

    /// From here on a sound is drawn, in decibels below the loudest.
    private static let range = 42.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bar.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        bar.anchorPoint = .zero
        layer?.addSublayer(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { link?.invalidate() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        draw(level)
    }

    override func seenChanged() {
        if isSeen, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = FramePace.bars.range()
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !isSeen, let link {
            link.invalidate()
            self.link = nil
            last = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let time = link.targetTimestamp, passed = min(0.2, max(0, time - (last ?? time)))
        last = time
        let now = Self.height(of: read())
        // Up at once, and down within half a second.
        let next = max(now, level - passed * 2.2)
        guard abs(next - level) * bounds.width >= 0.5 else { return }
        level = next
        draw(next)
    }

    static func height(of peak: Float) -> Double { peak <= 0 ? 0 : min(1, max(0, 1 + 20 * log10(Double(peak)) / range)) }

    private func draw(_ level: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: 0, y: 0, width: level <= 0 ? 0 : max(bounds.height, bounds.width * level), height: bounds.height)
        bar.cornerRadius = bounds.height / 2
        CATransaction.commit()
    }
}
