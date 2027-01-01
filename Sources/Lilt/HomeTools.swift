import AppKit
import LiltCore
import SwiftUI

/// Home's row of tools, in the user's order. The timers' own buttons stand apart from the rest.
///
/// With more tools than room for their words, the last ones show only their symbol.
struct HomeToolRow: View {
    let tools: [HomeTool]
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandKeepAwake) private var isKeepAwake
    @LocalState private var isTyping = false

    var body: some View {
        let motion = motion ?? MotionSystem(), shift = motion.spring(.shift), gap = openSize.scale(6)
        let words = words(gap: gap)
        HStack(spacing: gap) {
            ForEach(tools, id: \.self) { tool in
                if tool == .timers, tools.first != tool { Spacer(minLength: 0) }
                Group {
                    switch tool {
                    case .focus: FocusTool(hasWord: words.contains(tool))
                    case .stayAwake: StayAwakeTool(hasWord: words.contains(tool))
                    case .timers: TimerTools(isTyping: $isTyping, send: send)
                    case .clipboard: GoingTool(tool: tool, hasWord: words.contains(tool), help: "Go to what you copied") { $0?.showClipboard(.history) }
                    case .notes: GoingTool(tool: tool, hasWord: words.contains(tool), help: "Go to your notes") { $0?.showClipboard(.scratchpad) }
                    case .mirror: GoingTool(tool: tool, hasWord: words.contains(tool), help: "Turn on the camera and see how you look") { _ in
                        send(.selectPage(.activity(IslandModel.mirrorID)))
                    }
                    case .settings: GoingTool(tool: tool, hasWord: words.contains(tool), help: "Open Lilt's settings") { $0?.openSettings() }
                    }
                }
                .transition(.islandFade(motion))
                if tool == .timers, tools.last != tool { Spacer(minLength: 0) }
            }
        }
        .jumpsWithReduceMotion()
        .animation(.spring(response: shift.response, dampingFraction: shift.dampingRatio), value: words)
        .frame(width: width, height: openSize.scale(26), alignment: .leading)
    }

    private func words(gap: Double) -> Set<HomeTool> {
        HomeTool.withWords(tools, wide: { tool in
            switch tool {
            // The space on either side of them has a gap of its own.
            case .timers: TimerTools.width(isTyping: isTyping, openSize) + gap * Double((tools.first == tool ? 0 : 1) + (tools.last == tool ? 0 : 1))
            case .stayAwake: ToolLabel.width(symbol: StayAwakeTool.symbol(isKeepAwake), word: StayAwakeTool.word(isKeepAwake), openSize)
            default: ToolLabel.width(symbol: tool.symbol, word: tool.title, openSize)
            }
        }, narrow: openSize.scale(26), gap: gap, room: width)
    }
}

/// A tool's symbol, with its word behind it where there is room.
private struct ToolLabel: View {
    let symbol: String
    let word: String
    let hasWord: Bool
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(4)) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(10.5), weight: .semibold))
                .accessibilityHidden(true)
            if hasWord { Text(word).fixedSize() }
        }
    }

    @MainActor private static var measured: [String: Double] = [:]

    /// How wide the button is with its word. Measured once for each size, as Home is drawn again with every move of the pointer.
    @MainActor static func width(symbol: String?, word: String, _ openSize: OpenSize) -> Double {
        let key = "\(openSize.rawValue) \(symbol ?? "") \(word)"
        if let width = measured[key] { return width }
        let system = NSFont.systemFont(ofSize: openSize.scale(12), weight: .semibold)
        let font = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 0) } ?? system
        var width = 2 * openSize.scale(11) + ceil((word as NSString).size(withAttributes: [.font: font]).width)
        if let symbol {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: openSize.scale(10.5), weight: .semibold))
            width += openSize.scale(4) + ceil(image.map { Double($0.size.width) } ?? openSize.scale(14))
        }
        measured[key] = width
        return width
    }
}

private struct FocusTool: View {
    let hasWord: Bool
    @Environment(\.islandActions) private var actions

    var body: some View {
        Button { actions?.startFocus(FocusSession()) } label: { ToolLabel(symbol: HomeTool.focus.symbol, word: HomeTool.focus.title, hasWord: hasWord) }
            .buttonStyle(PillButtonStyle(isRound: !hasWord))
            .fixedSize()
            .help("Focus for 25 minutes, then a break of 5. The fourth break is longer.")
            .accessibilityLabel("Start focus session")
    }
}

private struct StayAwakeTool: View {
    let hasWord: Bool
    @Environment(\.islandActions) private var actions
    @Environment(\.islandKeepAwake) private var isKeepAwake

    static func symbol(_ isKeepAwake: Bool) -> String { isKeepAwake ? "cup.and.saucer.fill" : "cup.and.saucer" }
    static func word(_ isKeepAwake: Bool) -> String { isKeepAwake ? "Awake" : "Stay Awake" }

    var body: some View {
        Button { actions?.toggleKeepAwake() } label: { ToolLabel(symbol: Self.symbol(isKeepAwake), word: Self.word(isKeepAwake), hasWord: hasWord) }
            .buttonStyle(PillButtonStyle(tint: isKeepAwake ? LiltStyle.timer : nil, isRound: !hasWord))
            .fixedSize()
            .help(isKeepAwake ? "Turn off Stay Awake (right-click for durations)" : "Keep display awake for 1 hour (right-click for durations)")
            .accessibilityLabel(isKeepAwake ? "Turn off stay awake" : "Stay awake")
            .contextMenu {
                ForEach(KeepAwakePreset.allCases, id: \.self) { preset in
                    Button(preset.title) { actions?.startKeepAwake(preset.duration) }
                }
                if isKeepAwake {
                    Divider()
                    Button("Turn Off") { actions?.toggleKeepAwake() }
                }
            }
    }
}

/// A tool that takes the user somewhere.
private struct GoingTool: View {
    let tool: HomeTool
    let hasWord: Bool
    let help: String
    let go: (IslandActions?) -> Void
    @Environment(\.islandActions) private var actions

    var body: some View {
        Button { go(actions) } label: { ToolLabel(symbol: tool.symbol, word: tool.title, hasWord: hasWord) }
            .buttonStyle(PillButtonStyle(isRound: !hasWord))
            .fixedSize()
            .help(help)
            .accessibilityLabel(tool.title)
    }
}

/// The usual lengths, and a plus that becomes the field for any other one.
private struct TimerTools: View {
    @Binding var isTyping: Bool
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    private static let minutes = [5, 10, 25]

    var body: some View {
        if isTyping {
            CustomTimerInputField(start: { actions?.startTimer($0, $1) }) {
                isTyping = false
                send(.editing(false))
            }
        } else {
            HStack(spacing: openSize.scale(6)) {
                Image(systemName: HomeTool.timers.symbol).font(.system(size: openSize.scale(12), weight: .semibold)).foregroundStyle(LiltStyle.tertiary)
                    .accessibilityHidden(true)
                ForEach(Self.minutes, id: \.self) { minutes in
                    Button("\(minutes)m") { actions?.startTimer(TimeInterval(minutes * 60), "\(minutes) min") }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                        .help("Start a timer for \(minutes) minutes")
                        .accessibilityLabel("\(minutes) minute timer")
                }
                Button {
                    isTyping = true
                    send(.editing(true))
                } label: { Image(systemName: "plus") }
                    .buttonStyle(IslandButtonStyle(size: 26))
                    .help("Type a timer: 45m, 1h30m or 15m tea")
                    .accessibilityLabel("Another timer")
            }
        }
    }

    static func width(isTyping: Bool, _ openSize: OpenSize) -> Double {
        if isTyping { return openSize.scale(CustomTimerInputField.width) }
        let lengths = minutes.reduce(0) { $0 + ToolLabel.width(symbol: nil, word: "\($1)m", openSize) }
        // The symbol before them, the plus after them, and the gaps between.
        return openSize.scale(16 + 26 + 6 * Double(minutes.count + 1)) + lengths
    }
}
