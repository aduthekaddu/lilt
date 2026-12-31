import LiltCore
import SwiftUI

/// How the Mac is doing: four meters with their last minute, the apps that use the most, and power, battery and
/// heat. The figures come from `VitalsMonitor`, which looks only while this page shows.
struct VitalsExpanded: View {
    @Environment(\.vitals) private var monitor
    @Environment(\.islandOpenSize) private var openSize

    private static let gap = 16.0

    var body: some View {
        let ledger = monitor?.ledger ?? VitalsLedger()
        let reading = ledger.reading
        VStack(alignment: .leading, spacing: openSize.scale(13)) {
            HStack(alignment: .top, spacing: openSize.scale(Self.gap)) {
                RankingMeter(meter: .cpu, title: "CPU", value: reading.map { .percent($0.cpu) }, trace: ledger.cpu.values, count: ledger.count, color: Self.cpu)
                if ledger.hasGraphics {
                    MeterColumn(title: "GPU", value: reading?.gpu.map { .percent($0) }, trace: ledger.gpu.values, count: ledger.count, color: Self.gpu)
                }
                RankingMeter(meter: .memory, title: "Memory", value: reading.map { .memory($0.memoryUsed) }, trace: ledger.memory.values, count: ledger.count,
                             color: Self.memory, pressure: reading?.pressure ?? .normal)
                NetworkMeter(reading: reading, ledger: ledger)
            }
            // Two halves, so with four meters the right one starts under the third.
            HStack(alignment: .top, spacing: openSize.scale(Self.gap)) {
                TopApps(reading: reading, ranking: monitor?.ranking ?? .cpu)
                VitalsFacts(reading: reading, hasBattery: ledger.hasBattery).frame(maxWidth: .infinity)
            }
        }
    }

    static let cpu = LiltStyle.defaultAccent
    static let gpu = Color(red: 0.68, green: 0.56, blue: 1.0)
    static let memory = LiltStyle.rest
    static let network = Color(red: 0.40, green: 0.80, blue: 1.0)
}

/// A figure with its last minute below.
private struct MeterColumn: View {
    let title: String
    let value: Quantity?
    let trace: [Double]
    let count: Int
    let color: Color
    var warms = true
    /// What stands at the right of the title.
    var aside: Text?
    var isChosen = false
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: openSize.scale(4)) {
                Text(title).foregroundStyle(isChosen ? LiltStyle.primary : LiltStyle.secondary)
                Spacer(minLength: 0)
                aside.foregroundStyle(LiltStyle.tertiary)
            }
            .font(.system(size: openSize.scale(11), weight: .medium)).monospacedDigit()
            .frame(height: openSize.scale(14))
            Figure(value: value).frame(height: openSize.scale(27), alignment: .leading)
            TraceStrip(values: trace, count: count, color: color, warms: warms)
                .frame(height: openSize.scale(28))
                .padding(.top, openSize.scale(3))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A large number and its small unit. A dash stands there until the first reading, so nothing moves when it comes.
private struct Figure: View {
    let value: Quantity?
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: openSize.scale(value?.unit == "%" ? 1 : 3)) {
            Text(value?.number ?? "–")
                .font(.system(size: openSize.scale(22), weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(value == nil ? LiltStyle.tertiary : LiltStyle.primary)
            Text(value?.unit ?? "").font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded)).foregroundStyle(LiltStyle.secondary)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// A meter that apps can be ranked by. A click ranks them.
private struct RankingMeter: View {
    let meter: VitalsMeter
    let title: String
    let value: Quantity?
    let trace: [Double]
    let count: Int
    let color: Color
    var pressure = MemoryPressure.normal
    @Environment(\.vitals) private var monitor

    private var note: String? {
        switch pressure {
        case .normal: nil
        case .high: "Tight"
        case .critical: "Full"
        }
    }

    private var strain: Color? {
        switch pressure {
        case .normal: nil
        case .high: LiltStyle.timer
        case .critical: LiltStyle.warning
        }
    }

    var body: some View {
        let isChosen = monitor?.ranking == meter
        Button { monitor?.ranking = meter } label: {
            // How full memory is says little, so its line warns by the pressure and not by its height.
            MeterColumn(title: title, value: value, trace: trace, count: count, color: strain ?? color, warms: meter == .cpu,
                        aside: note.map { Text($0).foregroundStyle(strain ?? color) }, isChosen: isChosen)
                .contentShape(Rectangle())
        }
        .buttonStyle(MeterButtonStyle())
        .help("Rank the apps by \(meter == .cpu ? "processor" : "memory")")
        .accessibilityLabel(Text("\(title), \(value?.text ?? "measuring")\(note.map { ", \($0)" } ?? "")"))
        .accessibilityHint(Text("Ranks the apps by it"))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The wash reaches past the meter, so the figures stay in line with the page's edge.
private struct MeterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @LocalState private var hovering = false
        @Environment(\.islandMotion) private var motion
        @Environment(\.islandOpenSize) private var openSize

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: openSize.scale(9), style: .continuous)
                        .fill(Color.white.opacity(configuration.isPressed ? 0.13 : (hovering ? 0.075 : 0)))
                        .padding(.horizontal, openSize.scale(-7)).padding(.vertical, openSize.scale(-4))
                }
                .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

private struct NetworkMeter: View {
    let reading: VitalsReading?
    let ledger: VitalsLedger

    /// Below this a line stays low: 200 KB a second is what a Mac at rest does now and then.
    private static let floor = 200_000.0

    var body: some View {
        let up = reading.map { Quantity.speed($0.upload) }
        MeterColumn(title: "Network", value: reading.map { .speed($0.download) }, trace: ledger.download.scaled(floor: Self.floor), count: ledger.count,
                    color: VitalsExpanded.network, warms: false, aside: up.map { Text("↑ \($0.number) \($0.unit.replacingOccurrences(of: "/s", with: ""))") })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Network, \(reading.map { "down \(Quantity.speed($0.download).text), up \(Quantity.speed($0.upload).text)" } ?? "measuring")"))
    }
}

/// The three apps that use the most, each with what it takes of the processor and of memory.
private struct TopApps: View {
    let reading: VitalsReading?
    let ranking: VitalsMeter
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let apps = reading?.top(3, by: ranking) ?? []
        VStack(spacing: 0) {
            ForEach(apps) { AppRow(use: $0, ranking: ranking).transition(.opacity) }
        }
        .frame(maxWidth: .infinity, minHeight: openSize.scale(3 * AppRow.height), alignment: .top)
        .animation(motion?.reduceMotion == true ? nil : .spring(response: 0.42, dampingFraction: 0.88), value: apps.map(\.id))
    }
}

private struct AppRow: View {
    static let height = 19.0

    let use: AppUse
    let ranking: VitalsMeter
    @LocalState private var hovering = false
    @LocalState private var icon: NSImage?
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let cpu = Quantity.percent(use.cpu), memory = Quantity.memory(use.memory)
        Button { actions?.showUse(use) } label: {
            HStack(spacing: openSize.scale(7)) {
                Group {
                    if use.isSystem {
                        Image(systemName: "apple.logo").font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.secondary)
                    } else if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "terminal.fill").font(.system(size: openSize.scale(10), weight: .medium)).foregroundStyle(LiltStyle.tertiary)
                    }
                }
                .frame(width: openSize.scale(15), height: openSize.scale(15))
                Text(use.name).foregroundStyle(LiltStyle.primary).truncationMode(.middle)
                Spacer(minLength: openSize.scale(4))
                Text(cpu.text).foregroundStyle(ranking == .cpu ? LiltStyle.primary : LiltStyle.tertiary)
                    .frame(width: openSize.scale(34), alignment: .trailing)
                Text(use.isSystem ? "" : memory.text).foregroundStyle(ranking == .memory ? LiltStyle.primary : LiltStyle.tertiary)
                    .frame(width: openSize.scale(50), alignment: .trailing)
            }
            .font(.system(size: openSize.scale(11.5), weight: .medium)).monospacedDigit()
            .lineLimit(1)
            .frame(height: openSize.scale(Self.height))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous).fill(Color.white.opacity(hovering ? 0.09 : 0))
                .padding(.horizontal, openSize.scale(-6))
        }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
        .task(id: use.id) { if !use.isSystem { icon = await FileIconCache.shared.icon(for: use.id) } }
        .help(use.isSystem ? "macOS and the programs of other users, which only Activity Monitor can tell apart" : use.id)
        .accessibilityLabel(Text("\(use.name), \(cpu.text) of the processor\(use.isSystem ? "" : ", \(memory.text) of memory")"))
    }
}

private struct VitalsFacts: View {
    let reading: VitalsReading?
    let hasBattery: Bool
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        VStack(spacing: 0) {
            if hasBattery {
                let power = reading?.power
                row("Power", "bolt.fill", power?.load.map { Quantity.watts($0).text }) {
                    if let power, power.battery > 0.5 {
                        Text("Charging \(Quantity.watts(power.battery).text)").foregroundStyle(LiltStyle.charging)
                    }
                }
                .help(power.map(Self.explain) ?? "")
                row("Battery", "battery.75percent", power?.health.map { "\(Quantity.percent($0).text) health" }) {
                    if let cycles = power?.cycles { Text("\(cycles) \(cycles == 1 ? "cycle" : "cycles")").foregroundStyle(LiltStyle.tertiary) }
                }
                .help(power.map { "It holds \($0.health.map { Quantity.percent($0).text } ?? "part") of what it held when it was new, after \($0.cycles ?? 0) charges." } ?? "")
            } else {
                row("Swap", "arrow.left.arrow.right", reading.map { Quantity.memory($0.swapUsed).text }) { EmptyView() }
                    .help("What did not fit into memory and is on the disk.")
            }
            row("Heat", "thermometer.medium", reading?.heat.words, color: heatColor) { EmptyView() }
        }
    }

    private var heatColor: Color {
        switch reading?.heat ?? .normal {
        case .normal: LiltStyle.primary
        case .warm: LiltStyle.lowPower
        case .hot: LiltStyle.timer
        case .critical: LiltStyle.warning
        }
    }

    private static func explain(_ power: PowerFacts) -> String {
        let draws = power.load.map { "The Mac draws \(Quantity.watts($0).text)" } ?? "The Mac runs"
        if power.battery > 0.5 { return "\(draws), and \(Quantity.watts(power.battery).text) go into the battery." }
        return power.isPluggedIn ? "\(draws) from the power adapter." : "\(draws) from the battery."
    }

    private func row(_ title: String, _ symbol: String, _ value: String?, color: Color = LiltStyle.primary, @ViewBuilder aside: () -> some View) -> some View {
        HStack(spacing: openSize.scale(6)) {
            Image(systemName: symbol).symbolRenderingMode(.monochrome).font(.system(size: openSize.scale(9.5), weight: .semibold)).foregroundStyle(LiltStyle.tertiary)
                .frame(width: openSize.scale(14)).accessibilityHidden(true)
            Text(title).foregroundStyle(LiltStyle.secondary)
            Spacer(minLength: openSize.scale(4))
            aside()
            Text(value ?? "–").foregroundStyle(value == nil ? LiltStyle.tertiary : color)
        }
        .font(.system(size: openSize.scale(11.5), weight: .medium)).monospacedDigit()
        .lineLimit(1)
        .frame(height: openSize.scale(AppRow.height))
        .accessibilityElement(children: .combine)
    }
}
