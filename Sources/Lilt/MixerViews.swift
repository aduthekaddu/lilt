import AppKit
import LiltCore
import SwiftUI

/// Where the sound goes and how loud the Mac is, and below it the same for each app that plays. The figures come from
/// `MixerDesk`, which looks only while this page shows or an app is turned down.
struct MixerExpanded: View {
    @Environment(\.mixer) private var desk
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private static let top = 30.0, gap = 6.0, rows = 100.0
    /// More than these would be hard to hit.
    private static let most = 4

    var body: some View {
        VStack(spacing: openSize.scale(Self.gap)) {
            ZStack {
                if let note = desk.flatMap(MixerNote.init) { note.transition(fade) } else { MixerOutputRow(desk: desk).transition(fade) }
            }
            .frame(height: openSize.scale(Self.top))
            .animation(.easeOut(duration: 0.2), value: desk.flatMap(MixerNote.init)?.title)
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
            VStack(spacing: openSize.scale(shown.count > 3 ? 4 : Self.gap)) {
                ForEach(shown) { app in
                    MixerAppRow(app: app, desk: desk)
                        .frame(maxHeight: openSize.scale(56))
                        .transition(.opacity)
                }
                if all.count > shown.count {
                    Text("\(all.count - shown.count) more")
                        .font(.system(size: openSize.scale(10.5), weight: .medium)).foregroundStyle(LiltStyle.tertiary)
                        .frame(height: openSize.scale(12))
                }
            }
            .frame(maxHeight: .infinity)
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
            (title, detail, symbol, opensSettings) = ("Lilt hears nothing, so it can only mute", "Allow it in Settings, then move the slider again.", "exclamationmark.triangle.fill", true)
        } else {
            return nil
        }
    }

    var body: some View {
        HStack(spacing: openSize.scale(10)) {
            Image(systemName: symbol).font(.system(size: openSize.scale(14), weight: .semibold))
                .foregroundStyle(opensSettings ? LiltStyle.timer : LiltStyle.primary)
                .frame(width: openSize.scale(24))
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

private struct MixerOutputRow: View {
    let desk: MixerDesk?
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let output = desk?.output, name = output?.name ?? "Output"
        MixerSlider(name: "the Mac", level: output?.level, isMuted: output?.isMuted ?? false, tint: LiltStyle.neutralTint,
                    set: { desk?.setOutputLevel($0) }, toggle: { desk?.toggleOutputMute() }, pressLabel: { actions?.showOutputMenu() }) {
            Image(systemName: output?.symbol ?? "speaker.wave.2.fill").font(.system(size: openSize.scale(13), weight: .semibold))
                .frame(width: openSize.scale(22))
            Text(name)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: openSize.scale(8), weight: .bold)).opacity(0.55)
        }
        .help("Press the name to play through another device")
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("Play Through Another Device")) { actions?.showOutputMenu() }
    }
}

private struct MixerAppRow: View {
    let app: MixerApp
    let desk: MixerDesk?
    @LocalState private var icon: NSImage?
    @LocalState private var tint: Color?
    @Environment(\.islandOpenSize) private var openSize

    init(app: MixerApp, desk: MixerDesk?) {
        self.app = app
        self.desk = desk
        let icon = FileIconCache.shared.cached(app.id)
        _icon = LocalState(initialValue: icon)
        _tint = LocalState(initialValue: icon.map { ArtworkProvider.tint(of: $0) })
    }

    var body: some View {
        MixerSlider(name: app.name, level: app.volume, isMuted: app.isMuted, tint: tint ?? LiltStyle.neutralTint,
                    meter: isHeard ? { desk?.peak(of: app.id) ?? 0 } : nil,
                    set: { desk?.setVolume($0, of: app.id) }, toggle: { desk?.toggleMute(of: app.id) }) {
            Group {
                if let icon { Image(nsImage: icon).resizable().interpolation(.high) } else { Image(systemName: "app.fill").resizable().foregroundStyle(LiltStyle.track) }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: openSize.scale(32), maxHeight: openSize.scale(32))
            .saturation(app.isMuted ? 0.15 : 1)
            Text(app.name).opacity(app.isPlaying ? 1 : 0.6)
        }
        .help(app.isPlaying ? "" : "\(app.name) plays nothing now")
        .task(id: app.id) {
            guard icon == nil, let read = await FileIconCache.shared.icon(for: app.id) else { return }
            withAnimation(.easeOut(duration: 0.2)) { (icon, tint) = (read, ArtworkProvider.tint(of: read)) }
        }
    }

    /// Lilt hears only an app that it has turned down. One at full volume it leaves alone, and so there is nothing to show.
    private var isHeard: Bool { desk?.ledger.access == .granted && app.isPlaying && !app.isMuted && !app.isUntouched && app.volume > 0 }
}

/// A slider as tall as its row, in the colour of what it belongs to, with the button that mutes beside it. It is dragged
/// by any part, and then moves as far as the hand does, so that nothing gets loud by being touched. A click beside the
/// name sends it there.
private struct MixerSlider<Label: View>: View {
    let name: String
    /// Nil where there is no volume to set.
    let level: Double?
    let isMuted: Bool
    let tint: Color
    var meter: (() -> Float)?
    let set: (Double) -> Void
    let toggle: () -> Void
    var pressLabel: () -> Void = {}
    @ViewBuilder let label: Label

    @LocalState private var held: Double?
    /// Where the slider would stand without the way the hand has gone.
    @LocalState private var start = 0.0
    @LocalState private var isNear = false
    @LocalState private var labelEnd: CGFloat = 0
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private var percent: Int { Int(((level ?? 0) * 100).rounded()) }
    private var isSilent: Bool { isMuted || percent == 0 }
    private var symbol: String { isSilent ? "speaker.slash.fill" : percent < 34 ? "speaker.wave.1.fill" : percent < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill" }

    var body: some View {
        HStack(spacing: openSize.scale(8)) {
            GeometryReader { proxy in
                bar(proxy.size)
                    .contentShape(Rectangle())
                    .onHover { isNear = $0 }
                    .gesture(drag(proxy.size.width))
            }
            .accessibilityRepresentation {
                Slider(value: Binding(get: { level ?? 1 }, set: set), in: 0...1, step: 0.05) { Text("Volume of \(name)") }
                    .accessibilityValue(isMuted ? "Muted" : "\(percent) %")
                    .disabled(level == nil)
            }
            if level != nil {
                Button(action: toggle) { Image(systemName: symbol).modifier(SymbolChange()) }
                    .buttonStyle(IslandButtonStyle(size: 24, prominent: isSilent))
                    .help(isSilent ? "Unmute" : "Mute")
                    .accessibilityLabel(Text("Mute \(name)"))
                    .accessibilityAddTraits(isSilent ? .isSelected : [])
            }
        }
    }

    private func bar(_ size: CGSize) -> some View {
        let place = CGFloat(held ?? level ?? 0), colour = isMuted ? LiltStyle.neutralTint : tint, isHeld = held != nil
        // Under the name it would only be in the way of the letters, until somebody reaches for it.
        let hasHandle = place > 0.03 && !isMuted && (isNear || isHeld || size.width * place > labelEnd + openSize.scale(16))
        let shape = RoundedRectangle(cornerRadius: min(openSize.scale(14), size.height * 0.34), style: .continuous)
        return ZStack(alignment: .leading) {
            Rectangle().fill(colour.opacity(isNear || isHeld ? 0.19 : 0.14))
            filling(colour)
                .overlay(alignment: .trailing) { handle(size.height).opacity(hasHandle ? 1 : 0) }
                .frame(width: size.width * place)
            words
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .animation(isHeld || motion?.reduceMotion == true ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: level)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isNear)
        .animation(.easeOut(duration: 0.18), value: isMuted)
        .animation(.easeOut(duration: 0.12), value: isHeld)
    }

    private func filling(_ colour: Color) -> some View {
        let (near, far) = isMuted ? (0.14, 0.2) : (0.34, 0.58)
        return LinearGradient(colors: [colour.opacity(near), colour.opacity(far)], startPoint: .leading, endPoint: .trailing)
            .overlay { if let meter { LevelMeter(read: meter, tint: colour).allowsHitTesting(false) } }
    }

    /// The end stands out, as the handle that it is.
    private func handle(_ height: CGFloat) -> some View {
        let isHeld = held != nil
        return Capsule().fill(Color.white.opacity(isHeld ? 1 : isNear ? 0.85 : 0.5))
            .frame(width: openSize.scale(3), height: height * (isHeld ? 0.62 : 0.44))
            .padding(.trailing, openSize.scale(4))
    }

    private var words: some View {
        HStack(spacing: openSize.scale(7)) {
            HStack(spacing: openSize.scale(7)) { label }
                .background(GeometryReader { label in
                    Color.clear.onAppear { labelEnd = label.size.width }.onChange(of: label.size.width) { labelEnd = $1 }
                })
            Spacer(minLength: openSize.scale(8))
            Text(level == nil ? "Has a volume of its own" : isMuted ? "Muted" : "\(percent)%")
                .font(.system(size: openSize.scale(11.5), weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Color.white.opacity(isSilent || level == nil ? 0.5 : 0.8))
                .contentTransition(.numericText())
        }
        .font(.system(size: openSize.scale(12.5), weight: .semibold)).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(Color.white.opacity(isMuted ? 0.6 : 1))
        .padding(.leading, openSize.scale(7)).padding(.trailing, openSize.scale(14)).padding(.vertical, openSize.scale(3))
    }

    private func drag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let level, held != nil || abs(value.translation.width) >= 2 else { return }
                let gone = Double(value.translation.width / max(1, width))
                if held == nil { start = level - gone }
                move(to: start + gone)
            }
            .onEnded { value in
                if held != nil { held = nil } else if value.startLocation.x < labelEnd + openSize.scale(10) { pressLabel() } else if level != nil {
                    set(Self.caught(Double(value.location.x / max(1, width))))
                }
            }
    }

    private func move(to place: Double) {
        let next = Self.caught(place)
        guard next != held else { return }
        // The ends can be felt, so that full volume is found without looking.
        if held != nil, next == 0 || next == 1 { actions?.tick() }
        held = next
        set(next)
    }

    /// The ends catch a hand that is close.
    private static func caught(_ place: Double) -> Double { place < 0.02 ? 0 : place > 0.98 ? 1 : place }
}

/// How loud an app is at the moment: a light that runs along the filled part of its slider. It reads the level for each
/// picture while it can be seen, and sets one layer.
private struct LevelMeter: NSViewRepresentable {
    let read: () -> Float
    let tint: Color

    func makeNSView(context: Context) -> LevelMeterView { LevelMeterView() }
    func updateNSView(_ view: LevelMeterView, context: Context) {
        view.read = read
        view.tint = NSColor(tint)
    }
}

final class LevelMeterView: SeenView {
    var read: () -> Float = { 0 }
    var tint = NSColor.white {
        didSet { if tint != oldValue { recolour() } }
    }
    private let light = CAGradientLayer()
    private var link: CADisplayLink?
    private(set) var level = 0.0
    private var last: CFTimeInterval?
    var isTicking: Bool { link != nil }

    /// From here on a sound is drawn, in decibels below the loudest.
    private static let range = 42.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(light)
        recolour()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { link?.invalidate() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        // Until the first tick it shows the moment it came in.
        if !isTicking { level = max(level, Self.height(of: read())) }
        draw(level)
    }

    override func seenChanged() {
        if isSeen, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = FramePace.beat.range()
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
        show(read(), after: passed)
    }

    /// Up at once, and down within half a second.
    func show(_ peak: Float, after passed: TimeInterval) {
        let next = max(Self.height(of: peak), level - passed * 1.8)
        guard abs(next - level) * bounds.width >= 0.5 else { return }
        level = next
        draw(next)
    }

    static func height(of peak: Float) -> Double { peak <= 0 ? 0 : min(1, max(0, 1 + 20 * log10(Double(peak)) / range)) }

    /// Clear under the name and brightest near its end, so the words stay easy to read.
    private func recolour() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.colors = [0, 0.16, 0.6, 0].map { tint.withAlphaComponent($0).cgColor }
        light.locations = [0, 0.5, 0.94, 1]
        CATransaction.commit()
    }

    private func draw(_ level: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = CGRect(x: 0, y: 0, width: bounds.width * level, height: bounds.height)
        CATransaction.commit()
    }
}
