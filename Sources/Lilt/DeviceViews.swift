import LiltCore
import SwiftUI

// The batteries of the devices around the Mac: the rings of the pop-up, and the page with all of them.

extension DeviceBattery {
    var color: Color { isLow ? LiltStyle.warning : LiltStyle.charging }
}

/// A battery as a ring around its picture. It fills once as it comes up, and is still after that.
struct BatteryRing: View {
    let symbol: String
    /// Nil while macOS knows no level.
    let battery: DeviceBattery?
    let side: CGFloat
    /// Its place among those that come up with it. They fill one after the other.
    var place = 0
    @Environment(\.islandMotion) private var motion
    @LocalState private var hasCome = false

    /// Opens the ring at the top for the bolt, in parts of a turn on each side.
    private var gap: Double { battery?.isCharging == true ? 0.075 : 0 }

    var body: some View {
        let spring = (motion ?? MotionSystem()).progressSpring, width = max(2.5, side * 0.095)
        let level = battery.map { spring == nil || hasCome ? $0.level : 0 } ?? 0
        ZStack {
            Circle().trim(from: gap, to: 1 - gap)
                .stroke(LiltStyle.track, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let battery {
                Circle().trim(from: gap, to: gap + (1 - 2 * gap) * max(0.001, level))
                    .stroke(battery.color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(spring.map { .spring(response: $0.response * 1.6, dampingFraction: $0.dampingRatio).delay(Double(place) * 0.07) }, value: level)
            }
            // One bud is narrow and a keyboard is flat, so they are fitted rather than set in the same size.
            Image(systemName: symbol).resizable().scaledToFit().fontWeight(.medium)
                .foregroundStyle(battery == nil ? LiltStyle.secondary : LiltStyle.primary)
                .frame(width: side * 0.48, height: side * 0.45)
        }
        .padding(width / 2)
        .frame(width: side, height: side)
        .overlay(alignment: .top) {
            if battery?.isCharging == true {
                Image(systemName: "bolt.fill").font(.system(size: side * 0.24, weight: .bold)).foregroundStyle(LiltStyle.charging)
                    .offset(y: -side * 0.09)
            }
        }
        .onAppear { hasCome = true }
    }
}

/// A ring with what is left below it.
private struct LabelledRing: View {
    let symbol: String
    let battery: DeviceBattery?
    let side: CGFloat
    let text: CGFloat
    var place = 0

    var body: some View {
        VStack(spacing: side * 0.09) {
            BatteryRing(symbol: symbol, battery: battery, side: side, place: place)
            Text(battery.map { "\($0.percent)%" } ?? "–")
                .font(.system(size: text, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(battery.map { $0.isLow ? LiltStyle.warning : LiltStyle.primary } ?? LiltStyle.tertiary)
                .lineLimit(1).fixedSize()
        }
    }
}

// MARK: - The pop-up

/// What drops below the wings as a device connects or runs low: its name on the left, its batteries on the right.
struct DevicePeekDetail: View {
    let board: DeviceBoard
    let notch: NotchMetrics
    let hovered: Bool
    let dismiss: () -> Void

    var body: some View {
        let words = board.words, rings = board.rings
        let isLow = if case .low? = board.news { true } else { false }
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(words.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(LiltStyle.primary)
                Text(words.detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(isLow ? LiltStyle.warning : LiltStyle.secondary)
            }
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .top, spacing: 11) {
                ForEach(Array(rings.enumerated()), id: \.offset) { index, ring in
                    LabelledRing(symbol: ring.symbol, battery: ring.battery, side: 33, text: 10.5, place: index)
                }
            }
        }
        .padding(.horizontal, IslandLayout.peekInset)
        .frame(width: notch.width + 2 * IslandLayout.peekWing, height: IslandLayout.devicePeekHeight - 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(board.spoken))
        .overlay(alignment: .topLeading) {
            PeekDismissButton(shows: hovered, dismiss: dismiss)
                .frame(width: IslandLayout.peekInset, height: IslandLayout.peekDetailHeight)
        }
    }
}

// MARK: - The page

/// Every battery around the Mac, with those of one device on one card. A click on a card with sound takes the sound there.
struct DevicesExpanded: View {
    let board: DeviceBoard
    @Environment(\.islandOpenSize) private var openSize

    /// The room of one ring, and the space between two cards.
    private static let widest = 92.0, gap = 7.0

    var body: some View {
        let (rows, left) = board.rows
        let cells = rows.map { $0.reduce(0) { $0 + max(1, $1.batteries.count) } }.max() ?? 1, columns = max(1, left > 0 ? DeviceBoard.ringsInRow : cells)
        let room = IslandLayout.expandedSize(for: .devices, notch: NotchMetrics(width: 0, height: 0, hasNotch: true)).width - 2 * IslandLayout.pageInset
        let cell = min(Self.widest, (room + Self.gap) / Double(columns))
        // With a few rings the cards are narrower than the page, and the switch may need more room than they do.
        let wide = cell * Double(columns) - Self.gap
        VStack(spacing: openSize.scale(IslandLayout.deviceRowGap)) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: openSize.scale(Self.gap)) {
                    ForEach(row) { device in
                        DeviceCard(device: device, isPlaying: device.output != nil && device.output == board.output)
                            .frame(width: openSize.scale(cell * Double(max(1, device.batteries.count)) - Self.gap))
                    }
                    if left > 0, index == rows.count - 1 {
                        Text("+\(left)").font(.system(size: openSize.scale(13), weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.secondary)
                            .frame(width: openSize.scale(cell - Self.gap))
                            .accessibilityLabel(Text("\(left) more devices"))
                    }
                }
                .frame(width: openSize.scale(wide), height: openSize.scale(IslandLayout.deviceRowHeight), alignment: .leading)
            }
            if let listening = board.listening {
                ListeningSwitch(control: listening).frame(width: openSize.scale(max(wide, 350)), height: openSize.scale(IslandLayout.listeningRowHeight - IslandLayout.deviceRowGap))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DeviceCard: View {
    let device: ConnectedDevice
    let isPlaying: Bool
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        if let output = device.output, !isPlaying {
            Button { actions?.playThrough(output) } label: { content(note: "Play here", color: LiltStyle.secondary) }
                .buttonStyle(DeviceCardStyle())
                .help("Play sound through \(device.name)")
                .accessibilityLabel(Text("\(device.name), \(device.spokenBatteries)"))
                .accessibilityHint(Text("Plays sound here"))
        } else {
            content(note: isPlaying ? "Sound is here" : nil, color: LiltStyle.defaultAccent)
                .background(DeviceCardStyle.shape(openSize).fill(Color.white.opacity(DeviceCardStyle.rest)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(device.name), \(device.spokenBatteries)\(isPlaying ? ", sound plays here" : "")"))
        }
    }

    private func content(note: String?, color: Color) -> some View {
        VStack(spacing: openSize.scale(4)) {
            HStack(spacing: 0) {
                if device.batteries.isEmpty {
                    ring(device.kind.symbol, nil, 0)
                } else {
                    ForEach(Array(device.batteries.enumerated()), id: \.element.part) { index, battery in
                        ring(device.kind.symbol(of: battery.part), battery, index)
                    }
                }
            }
            VStack(spacing: openSize.scale(0.5)) {
                Text(device.shortName).font(.system(size: openSize.scale(10.5), weight: .medium)).foregroundStyle(LiltStyle.primary)
                    .lineLimit(note == nil ? 2 : 1).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                if let note { Text(note).font(.system(size: openSize.scale(9.5), weight: .medium)).foregroundStyle(color).lineLimit(1) }
            }
            .padding(.horizontal, openSize.scale(3))
            .frame(height: openSize.scale(27))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ring(_ symbol: String, _ battery: DeviceBattery?, _ place: Int) -> some View {
        LabelledRing(symbol: symbol, battery: battery, side: openSize.scale(36), text: openSize.scale(11), place: place).frame(maxWidth: .infinity)
    }
}

private struct DeviceCardStyle: ButtonStyle {
    static let rest = 0.055

    static func shape(_ openSize: OpenSize) -> some Shape { RoundedRectangle(cornerRadius: openSize.scale(13), style: .continuous) }

    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @LocalState private var hovering = false
        @Environment(\.islandMotion) private var motion
        @Environment(\.islandOpenSize) private var openSize

        var body: some View {
            configuration.label
                .background(DeviceCardStyle.shape(openSize).fill(Color.white.opacity(configuration.isPressed ? 0.17 : hovering ? 0.11 : DeviceCardStyle.rest)))
                .contentShape(DeviceCardStyle.shape(openSize))
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.97))
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// How much of the outside the headphones let in: one of the modes they have.
private struct ListeningSwitch: View {
    let control: ListeningControl
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize
    @Namespace private var space

    var body: some View {
        let spring = (motion ?? MotionSystem()).spring(.micro)
        HStack(spacing: 0) {
            ForEach(control.modes, id: \.self) { mode in
                let isChosen = mode == control.current
                Button { actions?.listen(mode) } label: {
                    Text(mode.title)
                        .font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded))
                        .foregroundStyle(isChosen ? LiltStyle.primary : LiltStyle.secondary)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, openSize.scale(10))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isChosen { Capsule().fill(Color.white.opacity(0.2)).matchedGeometryEffect(id: "chosen", in: space).padding(openSize.scale(2)) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .jumpsWithReduceMotion()
        .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: control.current)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Listening mode"))
    }
}
