import AppKit
import LiltCore
import LiltletKit
import SwiftUI

/// The open page of a Liltlet. Everything here is Lilt's: a Liltlet only says what stands where. The heading and the
/// blocks have fixed heights (`LiltletLayout`), so a card that comes every second moves nothing.
struct LiltletExpanded: View {
    let activity: Activity
    let page: LiltletPage
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private var failure: LiltletFailure? { if case .failed(let failure) = page.status { failure } else { nil } }

    var body: some View {
        let accent = LiltletInk.accent(page.accent)
        VStack(alignment: .leading, spacing: 0) {
            LiltletHeading(activity: activity, page: page, failure: failure, accent: accent)
                .frame(height: openSize.scale(LiltletLayout.heading))
            if let card = page.card {
                blocks(of: card, accent: accent)
                    // What it said last is still worth a look, and no longer worth a press.
                    .opacity(failure == nil ? 1 : 0.32)
                    .saturation(failure == nil ? 1 : 0.2)
                    .allowsHitTesting(failure == nil)
                    .accessibilityHidden(failure != nil)
                    .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration * 2), value: failure == nil)
            }
        }
        .environment(\.liltletAsk, LiltletAsk(id: activity.id, waiting: page.waiting))
    }

    private func blocks(of card: LiltletCard, accent: Color) -> some View {
        ForEach(Array(LiltletLayout.lines(of: card.body).enumerated()), id: \.offset) { _, line in
            HStack(alignment: line.allSatisfy(\.isOneControl) ? .center : .top, spacing: openSize.scale(LiltletLayout.halfGap)) {
                ForEach(Array(line.enumerated()), id: \.offset) { _, block in
                    LiltletBlockView(block: block, page: page, accent: accent, send: send)
                        .frame(height: openSize.scale(LiltletLayout.height(of: block)), alignment: .top)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if line.count == 1, line[0].isHalf { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
            }
            .padding(.top, openSize.scale(LiltletLayout.gap))
        }
    }
}

private extension LiltletBlock {
    /// Buttons and a field beside each other are not equally tall.
    var isOneControl: Bool {
        switch kind {
        case .buttons, .input: true
        case .rows, .gauges, .chart, .text: false
        }
    }
}

/// How the views of a card reach its Liltlet.
struct LiltletAsk {
    var id: ActivityID
    var waiting: LiltletPage.Wait?
}

private struct LiltletAskKey: EnvironmentKey { static let defaultValue: LiltletAsk? = nil }

extension EnvironmentValues {
    var liltletAsk: LiltletAsk? {
        get { self[LiltletAskKey.self] }
        set { self[LiltletAskKey.self] = newValue }
    }
}

enum LiltletInk {
    /// A colour that a Liltlet chose for a light page is hard to see on black, so a dark one is made lighter.
    static func accent(_ color: ActivityColor?) -> Color {
        guard let color else { return LiltStyle.defaultAccent }
        let luminance = 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue, least = 0.42
        guard luminance < least else { return LiltStyle.accent(color) }
        let share = (least - luminance) / (1 - luminance)
        func lighter(_ value: Double) -> Double { value + (1 - value) * share }
        return Color(red: lighter(color.red), green: lighter(color.green), blue: lighter(color.blue))
    }

    static func accent(_ hex: String?, or other: Color) -> Color { hex.flatMap { ActivityColor(hex: $0) }.map(accent) ?? other }
}

/// The symbol, the title with its line below, and the one large figure. What goes wrong is said here, in Lilt's words.
private struct LiltletHeading: View {
    let activity: Activity
    let page: LiltletPage
    let failure: LiltletFailure?
    let accent: Color
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let title = failure?.title ?? page.title
        let subtitle = failure?.detail ?? (page.status == .starting ? "Starting…" : page.card?.subtitle)
        HStack(spacing: openSize.scale(12)) {
            SharedSlot(activity: activity, role: .symbol, stage: .expanded)
                .background(RoundedRectangle(cornerRadius: openSize.scale(11), style: .continuous).fill((failure == nil ? accent : LiltStyle.timer).opacity(0.18)))
            VStack(alignment: .leading, spacing: openSize.scale(2)) {
                InPlaceSwap(key: title) {
                    Text(title).font(.system(size: openSize.scale(15), weight: .semibold)).foregroundStyle(LiltStyle.primary)
                }
                if let subtitle {
                    InPlaceSwap(key: subtitle) {
                        Text(subtitle).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary)
                    }
                    .help(failure == nil ? "" : subtitle)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(.accessibility, Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text([title, subtitle].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityAddTraits(.isStaticText)
            if let failure {
                if failure == .changed {
                    Button("Look at It") { actions?.liltlet(.settings, activity.id) }.buttonStyle(PillButtonStyle(tint: LiltStyle.timer)).fixedSize()
                } else {
                    Button("Try Again") { actions?.liltlet(.tryAgain, activity.id) }.buttonStyle(PillButtonStyle(tint: LiltStyle.timer)).fixedSize()
                }
            } else if let value = page.card?.value {
                Text(value)
                    .font(.system(size: openSize.scale(26), weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LiltStyle.primary)
                    .contentTransition(motion?.reduceMotion == true ? .identity : .numericText())
                    .animation(.snappy(duration: 0.3), value: value)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

private struct LiltletBlockView: View {
    let block: LiltletBlock
    let page: LiltletPage
    let accent: Color
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        switch block.kind {
        case .rows(let rows):
            VStack(spacing: 0) { ForEach(Array(rows.enumerated()), id: \.offset) { LiltletRowView(row: $1, accent: accent) } }
        case .gauges(let gauges):
            HStack(spacing: openSize.scale(10)) { ForEach(Array(gauges.enumerated()), id: \.offset) { LiltletGaugeView(gauge: $1, accent: accent) } }
        case .chart(let chart):
            LiltletChartView(chart: chart, cards: page.cards, accent: LiltletInk.accent(chart.accent, or: accent))
        case .buttons(let buttons):
            // Each as wide as its words, and narrower only when they do not fit.
            ViewThatFits(in: .horizontal) {
                row(of: buttons).fixedSize()
                row(of: buttons)
            }
        case .input(let input):
            LiltletInputView(input: input, page: page, accent: accent, send: send).id(input.id)
        case .text(let lines):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) {
                    Text($1).font(.system(size: openSize.scale(12), weight: .medium)).foregroundStyle(LiltStyle.secondary).lineLimit(1).frame(height: openSize.scale(LiltletLayout.line))
                }
            }
        }
    }

    private func row(of buttons: [LiltletButton]) -> some View {
        HStack(spacing: openSize.scale(8)) { ForEach(Array(buttons.enumerated()), id: \.offset) { LiltletButtonView(button: $1, accent: accent) } }
    }
}

// MARK: - Rows

private struct LiltletRowView: View {
    let row: LiltletRow
    let accent: Color
    @LocalState private var hovering = false
    @Environment(\.liltletAsk) private var ask
    @Environment(\.islandActions) private var actions
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    private var isWaiting: Bool { row.target.map { ask?.waiting == .target($0) } ?? false || row.action.map { ask?.waiting == .target($0.target) } ?? false }

    var body: some View {
        let showsAction = row.action != nil && hovering
        Group {
            if let target = row.target {
                Button { press(target) } label: { words(showsAction: showsAction) }
                    .buttonStyle(.plain)
                    .help(LiltletButtonView.help(target) ?? "")
            } else {
                words(showsAction: showsAction)
            }
        }
        .overlay(alignment: .trailing) {
            if let action = row.action {
                Button { press(action.target) } label: {
                    Image(systemName: action.symbol ?? "ellipsis").font(.system(size: openSize.scale(9.5), weight: .bold))
                        .foregroundStyle(action.style == .destructive ? LiltStyle.warning : LiltStyle.primary)
                        .frame(width: openSize.scale(18), height: openSize.scale(18))
                        .background(Circle().fill(Color.white.opacity(0.14)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(action.title)
                .accessibilityLabel(Text("\(action.title), \(row.title)"))
                .opacity(showsAction ? 1 : 0)
            }
        }
        .frame(height: openSize.scale(LiltletLayout.row))
        .background {
            RoundedRectangle(cornerRadius: openSize.scale(7), style: .continuous).fill(Color.white.opacity(hovering && (row.target != nil || row.action != nil) ? 0.09 : 0))
                .padding(.horizontal, openSize.scale(-7)).padding(.vertical, openSize.scale(1))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .jumpsWithReduceMotion()
    }

    private func words(showsAction: Bool) -> some View {
        let dims = row.isOn == true
        return HStack(spacing: openSize.scale(8)) {
            if let isOn = row.isOn {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: openSize.scale(13), weight: .medium))
                    .foregroundStyle(isOn ? accent : LiltStyle.tertiary)
                    .contentTransition(motion?.reduceMotion == true ? .identity : .symbolEffect(.replace))
                    .frame(width: openSize.scale(16))
            }
            if let symbol = row.symbol {
                Image(systemName: symbol).font(.system(size: openSize.scale(11.5), weight: .semibold))
                    .foregroundStyle(LiltletInk.accent(row.accent, or: LiltStyle.secondary))
                    .frame(width: openSize.scale(16))
            }
            title(dims: dims)
            Spacer(minLength: 0)
            if isWaiting {
                WaitRing(color: LiltStyle.secondary).frame(width: openSize.scale(11), height: openSize.scale(11)).transition(.opacity)
            } else if let value = row.value {
                Text(value).monospacedDigit().foregroundStyle(dims ? LiltStyle.tertiary : LiltStyle.primary)
                    .contentTransition(motion?.reduceMotion == true ? .identity : .numericText())
                    .animation(.snappy(duration: 0.3), value: value)
                    .layoutPriority(2)
            }
        }
        .font(.system(size: openSize.scale(12.5), weight: .medium))
        .lineLimit(1)
        .padding(.trailing, showsAction ? openSize.scale(25) : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([row.title, row.detail, row.value].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(row.isOn == true ? .isSelected : [])
    }

    /// The detail stands beside the title while there is room for a word or two of it, and otherwise not at all.
    private func title(dims: Bool) -> some View {
        let title = Text(row.title).foregroundStyle(dims ? LiltStyle.secondary : LiltStyle.primary)
        return ViewThatFits(in: .horizontal) {
            if let detail = row.detail {
                HStack(spacing: openSize.scale(8)) {
                    title.fixedSize()
                    Text(detail).font(.system(size: openSize.scale(11), weight: .medium)).foregroundStyle(LiltStyle.tertiary)
                        .frame(minWidth: openSize.scale(44), idealWidth: openSize.scale(44), maxWidth: .infinity, alignment: .leading)
                }
            }
            title
        }
    }

    private func press(_ target: LiltletTarget) { if let ask { actions?.liltlet(.press(target), ask.id) } }
}

// MARK: - Gauges

private struct LiltletGaugeView: View {
    let gauge: LiltletGauge
    let accent: Color
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    private var color: Color {
        guard gauge.warns else { return LiltletInk.accent(gauge.accent, or: accent) }
        return gauge.value >= 0.85 ? LiltStyle.warning : gauge.value >= 0.65 ? LiltStyle.timer : LiltletInk.accent(gauge.accent, or: accent)
    }

    var body: some View {
        let words = gauge.text ?? "\(Int((gauge.value * 100).rounded()))%"
        HStack(spacing: openSize.scale(9)) {
            ProgressRing(progress: gauge.value, color: color, lineWidth: openSize.scale(4)).frame(width: openSize.scale(25), height: openSize.scale(25)).padding(openSize.scale(2))
                .animation(.easeOut(duration: 0.3), value: color)
            VStack(alignment: .leading, spacing: openSize.scale(1)) {
                Text(words).font(.system(size: openSize.scale(13), weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(LiltStyle.primary)
                    .contentTransition(motion?.reduceMotion == true ? .identity : .numericText())
                    .animation(.snappy(duration: 0.3), value: words)
                Text(gauge.label).font(.system(size: openSize.scale(10.5), weight: .medium)).foregroundStyle(LiltStyle.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(gauge.label), \(words)"))
    }
}

// MARK: - Chart

private struct LiltletChartView: View {
    let chart: LiltletChart
    let cards: Int
    let accent: Color
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if chart.label != nil || chart.text != nil {
                HStack(spacing: openSize.scale(6)) {
                    Text(chart.label ?? "").foregroundStyle(LiltStyle.secondary)
                    Spacer(minLength: 0)
                    Text(chart.text ?? "").foregroundStyle(LiltStyle.primary).monospacedDigit()
                }
                .font(.system(size: openSize.scale(11), weight: .medium))
                .lineLimit(1)
                .frame(height: openSize.scale(LiltletLayout.chart.label), alignment: .top)
            }
            Group {
                if chart.moves {
                    TraceStrip(values: chart.shares, count: cards, color: accent, warms: false)
                } else {
                    Curve(shares: chart.shares, marker: chart.marker, color: accent)
                }
            }
            .frame(height: openSize.scale(LiltletLayout.chart.line))
            if !chart.marks.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(chart.marks.enumerated()), id: \.offset) { place, mark in
                        if place > 0 { Spacer(minLength: 2) }
                        Text(mark)
                    }
                }
                .font(.system(size: openSize.scale(9.5), weight: .medium)).monospacedDigit()
                .foregroundStyle(LiltStyle.tertiary)
                .lineLimit(1)
                .frame(height: openSize.scale(LiltletLayout.chart.marks), alignment: .bottom)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([chart.label ?? "Chart", chart.text].compactMap { $0 }.joined(separator: ", ")))
    }

    private struct Curve: View {
        let shares: [Double]
        let marker: Double?
        let color: Color
        @Environment(\.islandMotion) private var motion
        @Environment(\.islandOpenSize) private var openSize

        var body: some View {
            let spring = (motion ?? MotionSystem()).spring(.hud), dot = openSize.scale(9)
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    CurveShape(shares: shares, isFilled: true)
                        .fill(LinearGradient(colors: [color.opacity(0.36), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    CurveShape(shares: shares, isFilled: false).stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    if let marker {
                        let x = proxy.size.width * marker, y = CurveShape.y(at: marker, of: shares, in: proxy.size)
                        Rectangle().fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.28)], startPoint: .top, endPoint: .bottom))
                            .frame(width: 1, height: proxy.size.height).offset(x: x - 0.5)
                        // The ring is the page's black, so the dot stands off the line.
                        Circle().fill(.white).padding(openSize.scale(2)).background(Circle().fill(.black)).frame(width: dot, height: dot).offset(x: x - dot / 2, y: y - dot / 2)
                    }
                }
            }
            .jumpsWithReduceMotion()
            .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: shares)
            .animation(.spring(response: spring.response, dampingFraction: spring.dampingRatio), value: marker)
        }
    }
}

/// A smooth line that goes through every value and never above or below two that follow each other.
struct CurveShape: Shape {
    var shares: [Double]
    let isFilled: Bool
    /// Room for half the line at the top and the bottom.
    private static let inset = 2.0

    var animatableData: Shares {
        get { Shares(values: shares) }
        set { shares = newValue.values }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard shares.count > 1 else { return path }
        let step = rect.width / Double(shares.count - 1), points = shares.enumerated().map { CGPoint(x: rect.minX + Double($0) * step, y: rect.minY + Self.height(of: $1, in: rect.height)) }
        let slopes = Self.slopes(of: points.map { Double($0.y) })
        path.move(to: points[0])
        for index in 1..<points.count {
            let (a, b) = (points[index - 1], points[index])
            path.addCurve(to: b, control1: CGPoint(x: a.x + step / 3, y: a.y + slopes[index - 1] / 3), control2: CGPoint(x: b.x - step / 3, y: b.y - slopes[index] / 3))
        }
        if isFilled {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }

    private static func height(of share: Double, in height: Double) -> Double { inset + (1 - share) * (height - 2 * inset) }

    /// Where the line is at `place`, from 0 at its left end to 1 at its right one.
    static func y(at place: Double, of shares: [Double], in size: CGSize) -> Double {
        guard shares.count > 1 else { return size.height / 2 }
        let ys = shares.map { height(of: $0, in: size.height) }, slopes = Self.slopes(of: ys)
        let along = min(1, max(0, place)) * Double(ys.count - 1), index = min(ys.count - 2, Int(along)), t = along - Double(index)
        let (a, b) = (ys[index], ys[index + 1])
        return a * (1 + 2 * t) * (1 - t) * (1 - t) + slopes[index] * t * (1 - t) * (1 - t) + b * t * t * (3 - 2 * t) + slopes[index + 1] * t * t * (t - 1)
    }

    /// How steep the line is at each value, per step (Fritsch and Carlson, 1980, in the simple form with the harmonic mean).
    private static func slopes(of ys: [Double]) -> [Double] {
        let steps = zip(ys, ys.dropFirst()).map { $1 - $0 }
        return ys.indices.map { index in
            if index == 0 { return steps[0] }
            if index == ys.count - 1 { return steps[index - 1] }
            let (before, after) = (steps[index - 1], steps[index])
            return before * after <= 0 ? 0 : 2 * before * after / (before + after)
        }
    }

    /// The values as SwiftUI can move them. Another number of values is there at once.
    struct Shares: VectorArithmetic {
        var values: [Double]
        static let zero = Shares(values: [])
        var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
        mutating func scale(by factor: Double) { values = values.map { $0 * factor } }
        static func + (a: Self, b: Self) -> Self { combine(a, b, +) }
        static func - (a: Self, b: Self) -> Self { combine(a, b, -) }
        private static func combine(_ a: Self, _ b: Self, _ how: (Double, Double) -> Double) -> Self {
            if a.values.isEmpty { return Self(values: b.values.map { how(0, $0) }) }
            if b.values.isEmpty { return a }
            return a.values.count == b.values.count ? Self(values: zip(a.values, b.values).map(how)) : a
        }
    }
}

// MARK: - Buttons

private struct LiltletButtonView: View {
    let button: LiltletButton
    let accent: Color
    @LocalState private var copied = 0
    @LocalState private var showsCopied = false
    @Environment(\.liltletAsk) private var ask
    @Environment(\.islandActions) private var actions
    @Environment(\.selectedControl) private var selected
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    /// A button that copies shows it, whatever its words are.
    private var copies: String? { if case .copy = button.target { "doc.on.doc" } else { nil } }

    /// Lilt opens and copies, so Lilt says what.
    static func help(_ target: LiltletTarget) -> String? {
        switch target {
        case .press: nil
        case .link(let link): URL(string: link)?.host().map { "Opens \($0)" }
        case .copy: "Copies it"
        }
    }

    var body: some View {
        let isWaiting = ask?.waiting == .target(button.target)
        Button {
            guard let ask else { return }
            actions?.liltlet(.press(button.target), ask.id)
            if case .copy = button.target { copied += 1 }
        } label: {
            HStack(spacing: openSize.scale(5)) {
                if isWaiting {
                    WaitRing(color: .white).frame(width: openSize.scale(10), height: openSize.scale(10))
                } else if let symbol = showsCopied ? "checkmark" : button.symbol ?? copies {
                    Image(systemName: symbol).font(.system(size: openSize.scale(11), weight: .semibold))
                        .contentTransition(motion?.reduceMotion == true ? .identity : .symbolEffect(.replace))
                }
                Text(button.title).lineLimit(1)
                if case .link = button.target { Image(systemName: "arrow.up.right").font(.system(size: openSize.scale(8.5), weight: .bold)).opacity(0.6) }
            }
        }
        .modifier(Look(style: button.style, accent: accent))
        .overlay { if selected == .action(LiltletPage.actionID(button)) { Capsule(style: .circular).strokeBorder(LiltStyle.primary, lineWidth: 2) } }
        .help(Self.help(button.target) ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(button.title))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if let ask { actions?.liltlet(.press(button.target), ask.id) } }
        .task(id: copied) {
            guard copied > 0 else { return }
            showsCopied = true
            try? await Task.sleep(for: .seconds(1.2))
            showsCopied = false
        }
    }

    private struct Look: ViewModifier {
        let style: LiltletButton.Style
        let accent: Color

        @ViewBuilder func body(content: Content) -> some View {
            switch style {
            case .normal: content.buttonStyle(ActionPillStyle(destructive: false))
            case .destructive: content.buttonStyle(ActionPillStyle(destructive: true))
            case .prominent: content.buttonStyle(PillButtonStyle(tint: accent))
            }
        }
    }
}

/// Turns while a Liltlet has not answered. It comes late, so a quick answer shows none of it.
private struct WaitRing: View {
    let color: Color
    @LocalState private var turns = false
    @LocalState private var isLate = false
    @Environment(\.islandMotion) private var motion

    var body: some View {
        Circle().trim(from: 0, to: 0.7).stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .rotationEffect(.degrees(turns ? 360 : 0))
            .opacity(isLate ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.easeOut(duration: 0.15)) { isLate = true }
                // Still with Reduce Motion: the open ring says enough.
                guard motion?.reduceMotion != true else { return }
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { turns = true }
            }
            .accessibilityLabel("Waiting")
    }
}

// MARK: - Input

/// A field that is a capsule until it is pressed, as Lilt's own. What is typed goes to the Liltlet with Return, and the
/// field says so, since a Liltlet could ask for what it should not have.
private struct LiltletInputView: View {
    let input: LiltletInput
    let page: LiltletPage
    let accent: Color
    let send: (IslandEvent) -> Void
    @LocalState private var isTyping = false
    @LocalState private var hovering = false
    @LocalState private var typed: String?
    /// The refusal that was typed over.
    @LocalState private var answered = 0
    @Environment(\.islandActions) private var actions
    @Environment(\.liltletAsk) private var ask
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandOpenSize) private var openSize

    private var refusal: LiltletPage.Refusal? { page.refusal.flatMap { $0.input == input.id && $0.count != answered ? $0 : nil } }
    private var isWaiting: Bool { ask?.waiting == .input(input.id) }

    var body: some View {
        let tint = refusal == nil ? Color.white : LiltStyle.warning, text = typed ?? input.text ?? ""
        HStack(spacing: openSize.scale(8)) {
            if isTyping {
                LiltletField(text: text, placeholder: input.placeholder, name: page.manifest.name, isCleared: typed == "", typed: { typed = $0; answered = page.refusal?.count ?? 0 },
                             submit: submit) {
                    isTyping = false
                    send(.editing(false))
                }
                .frame(height: openSize.scale(16))
            } else {
                Text(text.isEmpty ? input.placeholder : text).foregroundStyle(text.isEmpty ? LiltStyle.tertiary : LiltStyle.primary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Group {
                if let refusal {
                    Text(refusal.reason).foregroundStyle(LiltStyle.warning)
                } else if isWaiting {
                    WaitRing(color: LiltStyle.secondary).frame(width: openSize.scale(11), height: openSize.scale(11))
                } else if isTyping {
                    HStack(spacing: openSize.scale(4)) {
                        Image(systemName: "return").font(.system(size: openSize.scale(9), weight: .semibold))
                        Text("to \(page.manifest.name)")
                    }
                    .foregroundStyle(LiltStyle.tertiary)
                }
            }
            .font(.system(size: openSize.scale(11), weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .transition(.opacity)
        }
        .font(.system(size: openSize.scale(12.5), weight: .medium))
        .padding(.horizontal, openSize.scale(12))
        .frame(height: openSize.scale(LiltletLayout.input))
        .background(Capsule().fill(tint.opacity(refusal != nil ? 0.16 : isTyping ? 0.14 : hovering ? 0.13 : 0.085)))
        .overlay(Capsule().strokeBorder(tint.opacity(refusal != nil ? 0.7 : isTyping ? 0.22 : 0), lineWidth: 0.75))
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .onTapGesture { begin() }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: refusal)
        .keyframeAnimator(initialValue: 0.0, trigger: motion?.reduceMotion == true ? 0 : page.refusal?.count ?? 0) { [openSize] field, shift in
            field.offset(x: openSize.scale(shift))
        } keyframes: { _ in
            CubicKeyframe(-5, duration: 0.06)
            CubicKeyframe(4, duration: 0.09)
            CubicKeyframe(-2, duration: 0.09)
            CubicKeyframe(0, duration: 0.09)
        }
        // What was sent is the Liltlet's now, unless it says no.
        .onChange(of: page.cards) { if isSent { (typed, isSent) = ("", false) } }
        .onChange(of: page.refusal) { isSent = false }
        .accessibilityElement(children: isTyping ? .contain : .ignore)
        .accessibilityLabel(Text(text.isEmpty ? input.placeholder : "\(input.placeholder), \(text)"))
        .accessibilityHint(Text("Goes to \(page.manifest.name)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { begin() }
    }

    @LocalState private var isSent = false

    private func begin() {
        guard !isTyping else { return }
        isTyping = true
        send(.editing(true))
    }

    private func submit(_ text: String) {
        guard let ask, !text.allSatisfy(\.isWhitespace) else { return }
        typed = text
        answered = page.refusal?.count ?? 0
        isSent = true
        actions?.liltlet(.submit(input.id, String(text.prefix(500))), ask.id)
    }
}

/// The AppKit field in it. SwiftUI's own gets the keyboard only in the active app, which Lilt never is.
private struct LiltletField: NSViewRepresentable {
    let text: String
    let placeholder: String
    let name: String
    /// The Liltlet took the last line, so the field is empty for the next.
    let isCleared: Bool
    let typed: (String) -> Void
    let submit: (String) -> Void
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: text)
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(12.5), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(placeholder)
        field.setAccessibilityHelp("Goes to \(name)")
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.view = self
        if isCleared, !field.stringValue.isEmpty { field.stringValue = "" }
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) { coordinator.finish() }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var view: LiltletField
        private var isFinished = false

        init(_ view: LiltletField) { self.view = view }

        func finish() {
            guard !isFinished else { return }
            isFinished = true
            view.close()
        }

        func controlTextDidChange(_ notification: Notification) { if let field = notification.object as? NSTextField { view.typed(field.stringValue) } }
        func controlTextDidEndEditing(_ notification: Notification) { finish() }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // It stays open for the next line.
                view.submit(control.stringValue)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finish()
                return true
            default: return false
            }
        }
    }
}

// MARK: - Closed

/// What the closed island shows at the right while a Liltlet works on.
struct LiltletMark: View {
    let page: LiltletPage
    @Environment(\.islandAccent) private var accent

    var body: some View {
        let color = accent ?? LiltletInk.accent(page.accent)
        if let text = page.live?.text {
            Text(text).font(LiltStyle.monoDigits).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
        } else if let progress = page.live?.progress {
            ProgressRing(progress: progress, color: color, lineWidth: 2.5).frame(width: 16, height: 16)
        } else {
            Circle().fill(color).frame(width: 6, height: 6)
        }
    }
}
