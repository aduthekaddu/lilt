import AppKit
import LiltCore
import SwiftUI

/// Opens the text field for the agent in view, or closes it.
struct AgentReplyButton: View {
    let session: AgentSession
    let size: CGFloat
    @Environment(\.agentDesk) private var desk

    var body: some View {
        if let desk, desk.takesWords {
            Button { if desk.writingTo == session.key { desk.stopWriting() } else { desk.write(to: session) } } label: { Image(systemName: "text.bubble").font(.system(size: size * 0.42, weight: .semibold)) }
                .buttonStyle(AgentButtonStyle(isMain: false, isDanger: false, height: size, size: size * 0.42, fills: false, isRound: true))
                .help(AgentReplyWords.title(session))
                .accessibilityLabel(Text(AgentReplyWords.title(session)))
        }
    }
}

/// What the user typed and the agent has not heard yet. A press takes it back.
struct AgentWaitingWords: View {
    let session: AgentSession
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandActions) private var actions
    @LocalState private var isHovered = false

    var body: some View {
        Button { actions?.takeBackWords(session.key) } label: {
            HStack(spacing: openSize.scale(4)) {
                Image(systemName: isHovered ? "xmark" : "text.bubble.fill").font(.system(size: openSize.scale(9), weight: .bold)).frame(width: openSize.scale(12))
                Text(isHovered ? "Take back" : session.remarks.count > 1 ? "\(session.remarks.count) for its next step" : "For its next step")
                    .font(.system(size: openSize.scale(11), weight: .semibold))
            }
            .foregroundStyle(session.key.agent.tintColor)
            .padding(.horizontal, openSize.scale(8))
            .frame(height: openSize.scale(22))
            .background(Capsule().fill(session.key.agent.tintColor.opacity(isHovered ? 0.24 : 0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help(session.remarks.map(\.words).joined(separator: "\n"))
        .accessibilityLabel(Text("Take back what waits for \(session.key.agent.displayName)'s next step: \(session.remarks.map(\.words).joined(separator: ", "))"))
    }
}

private extension AgentKind {
    var tintColor: Color { Color(red: tint.red, green: tint.green, blue: tint.blue) }
}

enum AgentReplyWords {
    static func title(_ session: AgentSession) -> String {
        switch session.request?.subject {
        case .questions: "Answer in your own words"
        case .permission: "Say no, and what to do instead"
        case .plan: "Say what to change in the plan"
        case nil: "Tell \(session.key.agent.displayName) something"
        }
    }

    /// In the empty field: what happens with the words.
    static func hint(_ session: AgentSession, answers: Bool, hasLine: Bool) -> String {
        let name = session.key.agent.displayName
        if answers {
            switch session.request?.subject {
            case .questions: return "Your own answer"
            case .permission: return hasLine ? "No, and what about this line?" : "No, and what to do instead"
            case .plan: return "Keep planning, and what to change"
            case nil: break
            }
        }
        if hasLine { return "What about this line?" }
        return session.reach == .wake ? "What should \(name) do next?" : "\(name) hears this with its next step"
    }
}

/// The text field in an agent's card. Return sends, Escape closes it and keeps the words for the next time.
struct AgentReplyBar: View {
    let session: AgentSession
    /// Takes all the room it is given, instead of as many rows as the words need.
    var fills = false
    let editing: (Bool) -> Void
    @Environment(\.agentDesk) private var desk
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        let draft = desk?.draft(for: session.key) ?? AgentDesk.Draft(), isEmpty = AgentRemark(draft.words).words.isEmpty, excess = AgentRemark.excess(draft.words)
        let cannotSend = isEmpty || excess > 0
        let hint = AgentReplyWords.hint(session, answers: draft.answering != nil && draft.answering == session.request?.asks, hasLine: draft.line != nil)
        VStack(alignment: .leading, spacing: openSize.scale(5)) {
            if excess > 0 {
                Text("\(excess) letters too many for one note").font(.system(size: openSize.scale(11), weight: .semibold)).foregroundStyle(LiltStyle.warning)
                    .padding(.leading, openSize.scale(9)).frame(height: openSize.scale(18))
            }
            if let line = draft.line { AgentLineChip(line: line) { desk?.forgetLine(for: session.key) } }
            HStack(alignment: .bottom, spacing: openSize.scale(7)) {
                AgentReplyField(words: draft.words, fontSize: fontSize, fills: fills, calls: desk?.calls ?? 0, label: AgentReplyWords.title(session),
                                keys: { desk?.takeKeys() ?? [] }, changed: { desk?.change($0, for: session) }, send: send, close: { desk?.stopWriting() }, editing: editing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if draft.words.isEmpty {
                            Text(hint)
                                .font(.system(size: fontSize, weight: .medium)).foregroundStyle(LiltStyle.tertiary).lineLimit(1)
                                .frame(height: AgentReplyField.rowHeight(fontSize)).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .frame(maxHeight: fills ? .infinity : nil, alignment: .top)
                    .padding(.vertical, openSize.scale(6))
                    .padding(.leading, openSize.scale(12))
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: openSize.scale(11), weight: .bold)).foregroundStyle(cannotSend ? LiltStyle.tertiary : Color.black)
                        .frame(width: openSize.scale(22), height: openSize.scale(22))
                        .background(Circle().fill(cannotSend ? Color.white.opacity(0.1) : LiltStyle.primary))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(cannotSend)
                .padding(openSize.scale(3))
                // What is typed covers it, and may be from before the agent asked.
                .help(hint)
                .accessibilityLabel(Text("Send"))
            }
            .frame(minHeight: openSize.scale(28), maxHeight: fills ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: openSize.scale(14), style: .continuous).fill(Color.white.opacity(0.12)))
        }
    }

    private var fontSize: CGFloat { openSize.scale(12.5) }

    private func send() {
        guard let taken = desk?.take(for: session.key) else { return }
        actions?.tellAgent(taken.remark, session.key, taken.answering)
    }
}

/// The line the words are about.
private struct AgentLineChip: View {
    let line: AgentRemark.Line
    let remove: () -> Void
    @Environment(\.islandOpenSize) private var openSize

    var body: some View {
        HStack(spacing: openSize.scale(6)) {
            Image(systemName: "text.bubble.fill").font(.system(size: openSize.scale(9)))
            Text(line.name).font(.system(size: openSize.scale(11), weight: .semibold)).foregroundStyle(LiltStyle.primary).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            Text(line.text.trimmingCharacters(in: .whitespaces)).font(.system(size: openSize.scale(10.5), weight: .medium, design: .monospaced)).lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: openSize.scale(8), weight: .bold)).frame(width: openSize.scale(18), height: openSize.scale(18)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Not about this line")
            .accessibilityLabel(Text("Not about this line"))
        }
        .foregroundStyle(LiltStyle.secondary)
        .padding(.leading, openSize.scale(9))
        .frame(height: openSize.scale(18))
    }
}

/// A text view that takes the keyboard as it appears. SwiftUI's own field gets it only in the active app, and Lilt never is that.
/// It grows with the words, up to three rows. Then it scrolls, and always by whole rows, so no cut letters show at its edge.
struct AgentReplyField: NSViewRepresentable {
    let words: String
    let fontSize: CGFloat
    let fills: Bool
    /// The keyboard comes back whenever this goes up.
    let calls: Int
    let label: String
    /// The keys that were pressed before the field was there, and that it has to make letters of.
    let keys: () -> [NSEvent]
    let changed: (String) -> Void
    let send: () -> Void
    let close: () -> Void
    let editing: (Bool) -> Void

    static let mostRows = 3

    static func rowHeight(_ fontSize: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        return (font.ascender - font.descender + font.leading).rounded(.up)
    }

    private static func attributes(_ fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (rowHeight(fontSize), rowHeight(fontSize))
        return [.font: NSFont.systemFont(ofSize: fontSize, weight: .medium), .paragraphStyle: paragraph, .foregroundColor: NSColor(LiltStyle.primary)]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let row = Self.rowHeight(fontSize)
        if fills { return CGSize(width: width, height: max(1, ((proposal.height ?? row) / row).rounded(.down)) * row) }
        // A new line at the end has a row of its own as soon as it is there.
        let text = NSAttributedString(string: words.isEmpty || words.hasSuffix("\n") ? words + " " : words, attributes: Self.attributes(fontSize))
        let whole = text.boundingRect(with: CGSize(width: width, height: row * CGFloat(Self.mostRows + 1)), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: width, height: min(max(1, (whole.height / row).rounded()), CGFloat(Self.mostRows)) * row)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Rows(), text = Field()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        text.drawsBackground = false
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.allowsUndo = true
        text.insertionPointColor = NSColor(LiltStyle.primary)
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.string = words
        style(text)
        text.delegate = context.coordinator
        text.onFocus = { [coordinator = context.coordinator] in coordinator.setEditing($0) }
        text.keys = { [coordinator = context.coordinator] in coordinator.field.keys() }
        scroll.documentView = text
        context.coordinator.calls = calls
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? Field else { return }
        let isResized = context.coordinator.field.fontSize != fontSize
        context.coordinator.field = self
        text.setAccessibilityLabel(label)
        // Letters typed before the field had the keyboard. While an input method composes a letter, its text is not final.
        if text.string != words, !text.hasMarkedText() {
            text.string = words
            style(text)
            text.setSelectedRange(NSRange(location: words.utf16.count, length: 0))
            text.scrollRangeToVisible(text.selectedRange())
        } else if isResized {
            style(text)
        }
        if context.coordinator.calls != calls {
            context.coordinator.calls = calls
            text.window?.makeFirstResponder(text)
            text.pressKeys()
        }
    }

    private func style(_ text: NSTextView) {
        let attributes = Self.attributes(fontSize)
        text.typingAttributes = attributes
        text.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: text.string.utf16.count))
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.setEditing(false) }

    /// Keeps the row with the caret in sight when the field changes its size, and leaves no empty rows below the words.
    final class Rows: NSScrollView {
        override func setFrameSize(_ size: NSSize) {
            let isNew = size != frame.size
            super.setFrameSize(size)
            guard isNew, let text = documentView as? NSTextView else { return }
            contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
            text.scrollRangeToVisible(text.selectedRange())
        }
    }

    final class Field: NSTextView {
        var onFocus: ((Bool) -> Void)?
        var keys: () -> [NSEvent] = { [] }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.makeFirstResponder(self)
            setSelectedRange(NSRange(location: string.utf16.count, length: 0))
            pressKeys()
        }

        func pressKeys() { for key in keys() { keyDown(with: key) } }

        override func becomeFirstResponder() -> Bool {
            let isDone = super.becomeFirstResponder()
            if isDone { onFocus?(true) }
            return isDone
        }

        override func resignFirstResponder() -> Bool {
            let isDone = super.resignFirstResponder()
            if isDone { onFocus?(false) }
            return isDone
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: AgentReplyField
        var calls = 0
        private var isEditing = false

        init(_ field: AgentReplyField) { self.field = field }

        func setEditing(_ now: Bool) {
            guard isEditing != now else { return }
            isEditing = now
            field.editing(now)
        }

        func textDidChange(_ notification: Notification) {
            if let text = notification.object as? NSTextView { field.changed(text.string) }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // Shift and Return start a new line, as in other chats.
                if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true { textView.insertNewlineIgnoringFieldEditor(nil) } else { field.send() }
            case #selector(NSResponder.cancelOperation(_:)): field.close()
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
            default: return false
            }
            return true
        }
    }
}
