import AppKit
import LiltCore
import SwiftUI

/// The quick line on the open island, as large as Home, whose place it takes. The answer stands right after the typed
/// words, as if the line finished itself; below it are what Return does, how the line was understood, and what else it
/// could mean.
struct QuickLineExpanded: View {
    let line: QuickLine
    let width: CGFloat
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.companion) private var companion

    static let textSize: CGFloat = 25

    var body: some View {
        // Home's two rows, so nothing jumps between the two.
        VStack(alignment: .leading, spacing: openSize.scale(10)) {
            words
                .frame(height: openSize.scale(50))
            Group {
                if line.text.isEmpty { QuickLineStart(line: line) } else { QuickLineFoot(line: line, send: send) }
            }
            .frame(width: width, height: openSize.scale(26), alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
        .onAppear { line.open() }
        .onDisappear { line.close() }
        // Read out once the typing pauses. Only VoiceOver needs it, and only then does anything wait.
        .task(id: line.chosen?.answer) {
            guard NSWorkspace.shared.isVoiceOverEnabled, let reading = line.chosen else { return }
            guard (try? await Task.sleep(for: .seconds(0.7))) != nil else { return }
            AccessibilityNotification.Announcement([reading.answer, reading.reading].filter { !$0.isEmpty }.joined(separator: ", ")).post()
        }
    }

    /// The typed words, the grey end of the one being typed, and the answer.
    private var words: some View {
        let size = openSize.scale(Self.textSize)
        let reading = line.chosen, ghost = line.ghost
        let typed = LineLetters.width(line.text, size), hint = ghost.isEmpty ? 0 : LineLetters.width(ghost, size)
        let answer = reading.map { LineAnswerView.width($0, size) } ?? 0
        let gap = openSize.scale(12), pip = companion == nil ? 0 : openSize.scale(34)
        // The answer gives way first and shrinks. What is typed keeps at least half the line, and scrolls.
        let room = answer == 0 ? width : max(width * 0.5, width - gap - answer)
        let field = line.text.isEmpty ? width - pip - gap : min(typed + LineField.caretRoom, room - hint)
        let used = field + hint + (answer == 0 ? 0 : gap + min(answer, width - gap - field - hint))
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            LineField(line: line, size: size, send: send)
                .frame(width: max(field, openSize.scale(20)), height: LineLetters.height(size))
                .mask {
                    // A line that is longer than its place goes out softly at its start. The caret is at its end.
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(field < typed ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: openSize.scale(12))
                        Color.black
                    }
                }
                .alignmentGuide(.firstTextBaseline) { _ in LineLetters.baseline(size) }
                // Not the field's own placeholder: AppKit ends the typing when that changes with the island's size.
                .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                    if line.text.isEmpty {
                        Text("Type anything")
                            .font(Font(LineLetters.font(size)))
                            .foregroundStyle(LiltStyle.tertiary)
                            .fixedSize()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if !ghost.isEmpty {
                Text(ghost)
                    .font(Font(LineLetters.font(size)))
                    .foregroundStyle(LiltStyle.tertiary)
                    // Right after the last letter, with the caret in between.
                    .padding(.leading, -LineField.caretRoom - 0.5)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            if let reading {
                LineAnswerView(reading: reading, size: size, refusals: line.refusals)
                    .padding(.leading, gap)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        // Anywhere on the line is the line.
        .onTapGesture { line.takeKeys() }
        .overlay(alignment: .trailing) {
            if let companion, line.text.isEmpty || used < width - pip {
                Button { companion.poke() } label: {
                    PipView(mood: mood(companion), tint: companion.skin.primaryColor, gaze: gaze(used), size: openSize.scale(32), blinks: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .transition(.islandFade(motion ?? MotionSystem()))
            }
        }
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: used < width - pip)
    }

    /// Pip reads along, unless something else is going on with it.
    private func mood(_ companion: CompanionModel) -> CompanionMood {
        guard companion.mood == .calm || companion.mood == .sleepy || companion.mood == .curious else { return companion.mood }
        return line.text.isEmpty ? companion.mood : line.chosen?.state == .refused ? .dizzy : .curious
    }

    private func gaze(_ used: CGFloat) -> CompanionGaze {
        let away = line.text.isEmpty ? width : width - used
        return CompanionGaze.looking(dx: -away, dy: openSize.scale(4), radius: openSize.scale(160))
    }
}

/// The letters of the line, measured the way they are drawn.
enum LineLetters {
    static func font(_ size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    static func width(_ text: String, _ size: CGFloat, weight: NSFont.Weight = .semibold) -> CGFloat {
        // Nothing longer than this fits, however narrow its letters are.
        ceil((String(text.prefix(300)) as NSString).size(withAttributes: [.font: font(size, weight: weight)]).width)
    }

    static func height(_ size: CGFloat) -> CGFloat {
        let font = font(size)
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// Where a field of this height puts the feet of its letters, from its top. AppKit rounds, so it is asked.
    @MainActor static func baseline(_ size: CGFloat) -> CGFloat {
        if let known = baselines[size] { return known }
        let field = NSTextField(labelWithString: "0")
        field.font = font(size)
        field.frame.size = NSSize(width: 100, height: height(size))
        let baseline = field.firstBaselineOffsetFromTop
        baselines[size] = baseline
        return baseline
    }

    /// One for each open size.
    @MainActor private static var baselines: [CGFloat: CGFloat] = [:]
}

/// What stands after the words: the answer, large, or what Return will do.
private struct LineAnswerView: View {
    let reading: LineReading
    let size: CGFloat
    let refusals: Int
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    /// An answer is as large as the words. An act is a little smaller, and what is only a guess is quiet.
    private static func scale(_ reading: LineReading) -> CGFloat {
        if reading.state == .refused || reading.isGuess { return 0.64 }
        return switch reading.kind {
        case .sum, .unit, .time, .date, .colour: 1
        default: 0.76
        }
    }

    static func width(_ reading: LineReading, _ size: CGFloat) -> CGFloat {
        let own = size * scale(reading)
        return LineLetters.width(reading.answer, own, weight: .bold) + own * 1.35 + 2
    }

    var body: some View {
        let own = size * Self.scale(reading)
        HStack(alignment: .firstTextBaseline, spacing: own * 0.24) {
            LineMark(reading: reading, size: own * 0.58, opacity: 0.75)
            Text(reading.answer)
                .font(.system(size: own, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(motion?.reduceMotion == true ? .identity : .numericText())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .foregroundStyle(reading.tint)
        .opacity(reading.state == .partial ? 0.45 : 1)
        .animation(motion?.reduceMotion == true ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: reading.answer)
        // Nothing of one kind of answer turns into another.
        .id(reading.kind)
        .keyframeAnimator(initialValue: 0.0, trigger: motion?.reduceMotion == true ? 0 : refusals) { answer, shift in
            answer.offset(x: openSize.scale(shift))
        } keyframes: { _ in
            CubicKeyframe(-5, duration: 0.06)
            CubicKeyframe(4, duration: 0.09)
            CubicKeyframe(-2, duration: 0.09)
            CubicKeyframe(0, duration: 0.09)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([reading.answer, reading.reading].filter { !$0.isEmpty }.joined(separator: ", ")))
    }
}

/// What a reading is about: the app's own icon, the colour itself, or a symbol.
private struct LineMark: View {
    let reading: LineReading
    let size: CGFloat
    let opacity: Double
    /// The last icon that was read, and whose it is.
    @LocalState private var read: (path: String, icon: NSImage)?

    private var path: String? { if case .open(let path) = reading.act { path } else { nil } }

    var body: some View {
        Group {
            if let color = reading.color {
                RoundedRectangle(cornerRadius: size * 0.35, style: .continuous).fill(LiltStyle.accent(color))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.35, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.75))
                    .frame(width: size * 1.25, height: size * 1.25)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            } else if let path, let icon = FileIconCache.shared.cached(path) ?? (read?.path == path ? read?.icon : nil) {
                // The picture has a margin of its own.
                Image(nsImage: icon).resizable().frame(width: size * 1.7, height: size * 1.7)
                    .padding(.horizontal, -size * 0.12)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.3 }
            } else {
                Image(systemName: reading.state == .refused ? "exclamationmark.circle.fill" : reading.symbol)
                    .font(.system(size: size, weight: .heavy))
                    .opacity(opacity)
            }
        }
        .accessibilityHidden(true)
        .task(id: path) {
            guard let path, let icon = await FileIconCache.shared.icon(for: path) else { return }
            read = (path, icon)
        }
    }
}

extension LineReading {
    var tint: Color {
        if state == .refused || isGuess { return LiltStyle.secondary }
        return switch kind {
        case .sum, .page, .undo, .hint: LiltStyle.defaultAccent
        case .unit, .time, .date: LiltStyle.rest
        case .timer, .focus, .awake: LiltStyle.timer
        case .colour, .snippet, .clip, .file, .app: LiltStyle.primary
        case .note: Color(red: 1.0, green: 0.84, blue: 0.35)
        case .command: LiltStyle.charging
        case .media: Color(red: 1.0, green: 0.45, blue: 0.62)
        }
    }
}

/// Under typed words: Return's button, how the line was read, and the other readings, as many as there is room for.
private struct QuickLineFoot: View {
    let line: QuickLine
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let others = line.others
        ViewThatFits(in: .horizontal) {
            ForEach((0...3).reversed(), id: \.self) { count in
                if count <= others.count { row(others.prefix(count), truncates: false) }
            }
            row(others.prefix(1), truncates: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ others: ArraySlice<(index: Int, reading: LineReading)>, truncates: Bool) -> some View {
        HStack(spacing: openSize.scale(6)) {
            if let reading = line.chosen {
                if reading.state == .ready {
                    Button { line.accept() } label: {
                        HStack(spacing: openSize.scale(5)) {
                            Image(systemName: "return").font(.system(size: openSize.scale(10), weight: .bold)).opacity(0.75).accessibilityHidden(true)
                            Text(reading.verb)
                        }
                    }
                    .buttonStyle(PillButtonStyle(tint: reading.isGuess ? nil : reading.tint))
                    .fixedSize()
                    .accessibilityLabel(Text("\(reading.verb) \(reading.answer)"))
                }
                if !reading.reading.isEmpty, !line.says(reading.reading) {
                    Text(reading.reading)
                        .font(.system(size: openSize.scale(12), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, openSize.scale(4))
                        .fixedSize(horizontal: !truncates, vertical: false)
                        .help(reading.reading)
                }
            }
            Spacer(minLength: 0)
            ForEach(others, id: \.index) { other in
                LinePill(reading: other.reading, words: other.reading.answer, help: other.reading.reading) { line.accept(other.index) }
                    .opacity(other.reading.state == .ready ? 1 : 0.6)
            }
        }
    }
}

/// Under an empty line: what runs and can be stopped, what can be undone, the last answers, and lines to try.
private struct QuickLineStart: View {
    let line: QuickLine
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...6).reversed(), id: \.self) { count in
                HStack(spacing: openSize.scale(6)) { ForEach(Array(pills.prefix(count).enumerated()), id: \.offset) { $0.element } }
            }
        }
    }

    private var pills: [LinePill] {
        var pills: [LinePill] = []
        pills += line.runs.prefix(2).map { run in
            LinePill(reading: run.stopping, words: run.stopping.answer, help: run.stopping.reading) { line.stop(run) }
        }
        if let undo = line.undoName {
            pills.append(LinePill(reading: LineReading(.undo, undo), words: "Undo \(undo)", help: "") { line.undo() })
        }
        pills += line.book.recent(2).map { entry in
            LinePill(reading: entry.reading, words: entry.answer, help: "\(entry.line) = \(entry.answer). Copies it again.") { line.copy(entry) }
        }
        pills += LineReader.examples.map { example in
            LinePill(reading: LineReader.sample(example), words: example, help: "Try it") { line.tryOut(example) }
        }
        return pills
    }
}

/// One more thing the line could do.
private struct LinePill: View {
    let reading: LineReading
    let words: String
    let help: String
    let press: () -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        Button(action: press) {
            HStack(spacing: openSize.scale(5)) {
                LineMark(reading: reading, size: openSize.scale(10), opacity: 1).foregroundStyle(LiltStyle.secondary)
                Text(words).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: openSize.scale(168))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(PillButtonStyle())
        .help(help)
        .accessibilityLabel(Text(help.isEmpty ? words : "\(words), \(help)"))
    }
}

/// Where the line is typed. An AppKit field, because Lilt is never the active app and SwiftUI gives its own fields the
/// keys only there.
private struct LineField: NSViewRepresentable {
    let line: QuickLine
    let size: CGFloat
    let send: (IslandEvent) -> Void

    /// The field's own margins and the caret.
    static let caretRoom: CGFloat = 6

    func makeCoordinator() -> Coordinator { Coordinator(line: line, send: send) }

    func makeNSView(context: Context) -> Field {
        let field = Field(line: line)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.textColor = NSColor(LiltStyle.primary)
        field.stringValue = line.text
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Quick line")
        field.setAccessibilityHelp("Type a sum, a conversion, a timer, a note, an app or a snippet")
        field.onFocus = { [weak coordinator = context.coordinator] in coordinator?.focused() }
        line.field = field
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let font = LineLetters.font(size)
        if field.font != font { field.font = font }
    }

    final class Field: NSTextField, QuickLineTyping {
        private let line: QuickLine
        fileprivate let editor = LineEditor()
        var onFocus: () -> Void = {}

        override class var cellClass: AnyClass? {
            get { LineCell.self }
            set {}
        }

        init(line: QuickLine) {
            self.line = line
            super.init(frame: .zero)
            editor.isFieldEditor = true
            editor.onMark = { [weak self] in
                guard let self else { return }
                self.line.type(self.editor.string, isComposing: true)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Two fingers can also bring the line into view. Then it waits for a click.
            if window != nil, line.wantsKeys || (window as? IslandPanel)?.isTyping?() != false { takeKeys() }
        }

        func takeKeys() {
            guard let window, window.firstResponder !== editor else { return }
            window.makeFirstResponder(self)
        }

        func show(_ text: String) {
            if editor.hasMarkedText() {
                editor.unmarkText()
                editor.inputContext?.discardMarkedText()
            }
            guard stringValue != text else { return }
            stringValue = text
            currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            // Undo would look for letters that are not there any more.
            editor.undoManager?.removeAllActions()
        }

        /// The place for the words changes with the answer after them. The caret stays in view.
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard currentEditor() != nil else { return }
            // AppKit cuts the editor to the new width, so what is past it could not come into view before the next key.
            editor.sizeToFit()
            editor.scrollRangeToVisible(editor.selectedRange())
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            // What is typed is what is read: no curly quotes, no dashes, no guesses.
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isGrammarCheckingEnabled = false
            editor.inlinePredictionType = .no
            editor.insertionPointColor = NSColor(LiltStyle.defaultAccent)
            // A line that was kept is there to be typed over.
            let end = (editor.string as NSString).length
            editor.selectedRange = line.isKept ? NSRange(location: 0, length: end) : NSRange(location: end, length: 0)
            line.settleKeys()
            onFocus()
            return true
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let line: QuickLine
        let send: (IslandEvent) -> Void

        init(line: QuickLine, send: @escaping (IslandEvent) -> Void) {
            self.line = line
            self.send = send
        }

        func focused() { send(.editing(true)) }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? Field else { return }
            line.type(field.stringValue, isComposing: field.editor.isComposing, isPasted: field.editor.isPasting)
        }

        func controlTextDidEndEditing(_ notification: Notification) { send(.editing(false)) }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): line.accept()
            // Option-Return
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): line.accept(whole: true)
            case #selector(NSResponder.insertTab(_:)): line.tab()
            case #selector(NSResponder.insertBacktab(_:)): line.choose(forward: false)
            case #selector(NSResponder.moveDown(_:)): line.arrow(up: false)
            case #selector(NSResponder.moveUp(_:)): line.arrow(up: true)
            case #selector(NSResponder.moveRight(_:)):
                // At the end of the line there is only the grey rest to go into.
                let isAtEnd = textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0)
                guard isAtEnd, !line.ghost.isEmpty else { return false }
                line.tab()
            case #selector(NSResponder.cancelOperation(_:)):
                if line.text.isEmpty { send(.escape) } else { line.clear() }
            default: return false
            }
            return true
        }
    }
}

private final class LineCell: NSTextFieldCell {
    /// The field's own, and not the one that all fields of a window share.
    override func fieldEditor(for controlView: NSView) -> NSTextView? { (controlView as? LineField.Field)?.editor }
}

/// What the letters go into while the line is typed on. It tells a word that an input method puts in place of its keys
/// from one that was pasted.
private final class LineEditor: NSTextView {
    /// True during the change that puts such a word in.
    private(set) var isComposing = false
    /// True during a paste, a drop, and anything else that comes from another place.
    private(set) var isPasting = false
    /// The word that is being composed has changed.
    var onMark: () -> Void = {}

    override func insertText(_ string: Any, replacementRange: NSRange) {
        isComposing = hasMarkedText()
        super.insertText(string, replacementRange: replacementRange)
        isComposing = false
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        isComposing = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isComposing = false
        onMark()
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        isPasting = true
        defer { isPasting = false }
        return super.readSelection(from: pasteboard, type: type)
    }
}

/// On Home: a line that looks ready to be typed on. A press opens it.
struct QuickLineOpener: View {
    let send: (IslandEvent) -> Void
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @LocalState private var isHovering = false

    var body: some View {
        Button { send(.openLine) } label: {
            HStack(spacing: openSize.scale(6)) {
                Image(systemName: "character.cursor.ibeam").font(.system(size: openSize.scale(11), weight: .semibold))
                Text("Type anything")
                Text("⌘K").foregroundStyle(LiltStyle.tertiary)
            }
            .font(.system(size: openSize.scale(12), weight: .medium, design: .rounded))
            .foregroundStyle(isHovering ? LiltStyle.primary : LiltStyle.secondary)
            .padding(.horizontal, openSize.scale(12))
            .frame(height: openSize.scale(30))
            .background(Capsule().fill(.white.opacity(isHovering ? 0.12 : 0.07)))
            .overlay(Capsule().strokeBorder(.white.opacity(isHovering ? 0.24 : 0.12), lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isHovering)
        .onHover { isHovering = $0 }
        .help("Sums, units, time zones, timers, notes, apps and your own snippets (⌘K)")
        .accessibilityLabel(Text("Quick line"))
    }
}
