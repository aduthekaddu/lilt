import AppKit
import LiltCore
import SwiftUI

/// Open Clipboard History & Quick Scratchpad page. Fits `IslandLayout.openPage(for: .clipboard)`
/// (`460 × 142` at Standard) so every OpenSize scale preserves exact `14 * factor` bottom padding.
struct ClipboardExpanded: View {
    let content: ClipboardContent
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @LocalState private var searchQuery = ""
    @LocalState private var isSearching = false
    @LocalState private var pageIndex = 0
    @LocalState private var copiedID: UUID? = nil

    private var activeAccent: Color { accent ?? LiltStyle.defaultAccent }
    private var cardsPerPage: Int { 3 }
    private var cardHeight: CGFloat { openSize.scale(108) }

    var body: some View {
        let filtered = content.filtered(query: searchQuery)
        let pageCount = max(1, Int((Double(filtered.count) / Double(cardsPerPage)).rounded(.up)))
        let clampedPage = min(max(0, pageIndex), pageCount - 1)
        let sliceStart = clampedPage * cardsPerPage
        let sliceEnd = min(filtered.count, sliceStart + cardsPerPage)
        let visibleItems = sliceStart < sliceEnd ? Array(filtered[sliceStart..<sliceEnd]) : []

        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            topBar(filteredCount: filtered.count)
                .frame(height: openSize.scale(26))

            Group {
                if content.mode == .history {
                    historyBody(items: visibleItems, total: filtered.count, page: clampedPage, pageCount: pageCount)
                } else {
                    scratchpadBody
                }
            }
            .frame(height: cardHeight)
            .jumpsWithReduceMotion()
        }
        .onChange(of: searchQuery) { _, _ in pageIndex = 0 }
        .onChange(of: content.mode) { _, newMode in
            if newMode != .history, isSearching {
                isSearching = false
                searchQuery = ""
                send(.editing(false))
            }
        }
    }

    // MARK: - Top bar

    @ViewBuilder
    private func topBar(filteredCount: Int) -> some View {
        HStack(spacing: openSize.scale(6)) {
            modeSwitch
            if content.mode == .history {
                if isSearching {
                    ClipboardSearchField(text: $searchQuery) {
                        isSearching = false
                        searchQuery = ""
                        send(.editing(false))
                    }
                    .frame(maxWidth: openSize.scale(140), maxHeight: openSize.scale(22))
                    .padding(.horizontal, openSize.scale(8))
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                } else {
                    Button {
                        isSearching = true
                        send(.editing(true))
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(IslandButtonStyle(size: 24))
                    .help("Search clipboard history")
                    .accessibilityLabel("Search clipboard")
                }
                Spacer(minLength: 0)
                if !content.copyStack.isEmpty {
                    Button {
                        actions?.popClipboardStack()
                    } label: {
                        Label("Pop \(content.copyStack.count)", systemImage: "text.line.first.and.arrowtriangle.forward")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(PillButtonStyle(tint: activeAccent))
                    .fixedSize()
                    .help("Copy the next item from your Copy Stack queue")
                    .accessibilityLabel("Pop next item from Copy Stack")
                }
                if content.removed > 0 {
                    Button("Undo") { actions?.undoClipboard() }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                }
                Button("Clear") { actions?.clearClipboard() }
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
                    .help("Clear unpinned clipboard items")
                    .opacity(content.items.contains(where: { !$0.isPinned }) ? 1 : 0.4)
                    .accessibilityHidden(!content.items.contains(where: { !$0.isPinned }))
            } else {
                Text(ScratchpadStats.summary(for: content.scratchpad))
                    .font(.system(size: openSize.scale(11), weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if content.scratchpadUndoAvailable {
                    Button("Undo") { actions?.undoScratchpad() }
                        .buttonStyle(PillButtonStyle())
                        .fixedSize()
                }
                Button("Copy") { actions?.copyScratchpad() }
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
                    .opacity(content.scratchpad.isEmpty ? 0.4 : 1)
                    .accessibilityLabel("Copy scratchpad")
                Button("Clear") { actions?.clearScratchpad() }
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
                    .opacity(content.scratchpad.isEmpty ? 0.4 : 1)
                    .accessibilityLabel("Clear scratchpad")
            }
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: openSize.scale(2)) {
            modePill("History", mode: .history)
            modePill("Notes", mode: .scratchpad)
        }
        .padding(openSize.scale(2))
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    private func modePill(_ title: String, mode: ClipboardViewMode) -> some View {
        let selected = content.mode == mode
        return Button {
            actions?.setClipboardMode(mode)
        } label: {
            Text(title)
                .font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? LiltStyle.primary : LiltStyle.secondary)
                .padding(.horizontal, openSize.scale(9))
                .frame(height: openSize.scale(22))
                .background(Capsule().fill(Color.white.opacity(selected ? 0.18 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - History body

    @ViewBuilder
    private func historyBody(items: [ClipboardItem], total: Int, page: Int, pageCount: Int) -> some View {
        if items.isEmpty {
            HStack(spacing: openSize.scale(10)) {
                Image(systemName: searchQuery.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                    .font(.system(size: openSize.scale(18), weight: .medium))
                    .foregroundStyle(LiltStyle.tertiary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: openSize.scale(2)) {
                    Text(searchQuery.isEmpty ? "Your clipboard history lives here" : "No matching clips")
                        .font(.system(size: openSize.scale(13), weight: .semibold))
                        .foregroundStyle(LiltStyle.primary)
                    Text(searchQuery.isEmpty ? "Copy text, links, colors, code, or images. Passwords are skipped automatically." : "Try a shorter search term.")
                        .font(.system(size: openSize.scale(11), weight: .medium))
                        .foregroundStyle(LiltStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, openSize.scale(14))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous).fill(Color.white.opacity(0.06)))
        } else {
            let hasLeft = page > 0
            let hasRight = page + 1 < pageCount
            let pagerWidth = openSize.scale(24)
            let gap = openSize.scale(7)
            let reserved = (hasLeft ? pagerWidth + gap : 0) + (hasRight ? pagerWidth + gap : 0)
            let cardWidth = max(openSize.scale(80), (CGFloat(width) - reserved - gap * CGFloat(cardsPerPage - 1)) / CGFloat(cardsPerPage))
            HStack(spacing: gap) {
                if hasLeft {
                    clipPager("chevron.left", label: "Newer clips", width: pagerWidth) { pageIndex = max(0, page - 1) }
                }
                ForEach(items) { item in
                    ClipboardCard(
                        item: item,
                        stackPosition: content.stackPosition(of: item.id),
                        isCopied: copiedID == item.id,
                        width: cardWidth,
                        height: cardHeight,
                        accent: activeAccent,
                        onCopy: {
                            guard actions?.copyClipboardItem(item.id) == true else { return }
                            copiedID = item.id
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                                MainActor.assumeIsolated {
                                    if copiedID == item.id { copiedID = nil }
                                }
                            }
                        }
                    )
                }
                if hasRight {
                    clipPager("chevron.right", label: "Older clips", width: pagerWidth) { pageIndex = min(pageCount - 1, page + 1) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func clipPager(_ symbol: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: openSize.scale(11), weight: .semibold))
                .foregroundStyle(LiltStyle.secondary)
                .frame(width: width, height: cardHeight)
                .background(RoundedRectangle(cornerRadius: openSize.scale(10), style: .continuous).fill(Color.white.opacity(0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(Text(label))
    }

    // MARK: - Scratchpad body

    private var scratchpadBody: some View {
        ScratchpadTextView(
            text: content.scratchpad,
            fontSize: openSize.scale(12.5),
            onChange: { actions?.updateScratchpad($0) },
            onEditingChanged: { send(.editing($0)) }
        )
        .padding(.horizontal, openSize.scale(10))
        .padding(.vertical, openSize.scale(8))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
    }
}

/// One rich clipboard history tile with smart color swatch, link host, code styling, Pin, and Copy Stack.
private struct ClipboardCard: View {
    let item: ClipboardItem
    let stackPosition: Int?
    let isCopied: Bool
    let width: CGFloat
    let height: CGFloat
    let accent: Color
    let onCopy: () -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @LocalState private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous)
        VStack(alignment: .leading, spacing: openSize.scale(6)) {
            HStack(spacing: openSize.scale(5)) {
                kindBadge
                Text(item.sourceApp ?? item.kind.label)
                    .font(.system(size: openSize.scale(10), weight: .semibold))
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let stackPosition {
                    Text("#\(stackPosition)")
                        .font(.system(size: openSize.scale(9), weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(accent)
                        .padding(.horizontal, openSize.scale(4))
                        .padding(.vertical, openSize.scale(1))
                        .background(Capsule().fill(accent.opacity(0.18)))
                }
                if item.isPinned || hovering {
                    Button { actions?.togglePinClipboardItem(item.id) } label: {
                        Image(systemName: item.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: openSize.scale(9), weight: .semibold))
                            .foregroundStyle(item.isPinned ? LiltStyle.timer : LiltStyle.tertiary)
                            .frame(width: openSize.scale(16), height: openSize.scale(16))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item.isPinned ? "Unpin clip" : "Pin clip")
                    .accessibilityLabel(item.isPinned ? "Unpin clip" : "Pin clip")
                }
            }

            cardPreview
            Spacer(minLength: 0)

            HStack {
                Text(isCopied ? "Copied" : item.kind.label)
                    .font(.system(size: openSize.scale(9.5), weight: .semibold))
                    .foregroundStyle(isCopied ? LiltStyle.charging : LiltStyle.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if hovering {
                    Button { actions?.toggleClipboardStack(item.id) } label: {
                        Image(systemName: stackPosition != nil ? "minus.circle.fill" : "plus.circle")
                            .font(.system(size: openSize.scale(11)))
                            .foregroundStyle(stackPosition != nil ? accent : LiltStyle.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(stackPosition != nil ? "Remove from Copy Stack" : "Queue in Copy Stack")
                    .accessibilityLabel(stackPosition != nil ? "Remove from Copy Stack" : "Add to Copy Stack")
                }
            }
        }
        .padding(openSize.scale(9))
        .frame(width: width, height: height, alignment: .topLeading)
        .background(shape.fill(Color.white.opacity(hovering ? 0.13 : 0.07)))
        .overlay(
            shape.strokeBorder(
                isCopied ? LiltStyle.charging.opacity(0.75) : (item.isPinned ? LiltStyle.timer.opacity(0.35) : Color.white.opacity(hovering ? 0.18 : 0.06)),
                lineWidth: isCopied ? 1.25 : 0.75
            )
        )
        .magneticSurface(maxTilt: 5, maxShift: 1.5, cornerRadius: openSize.scale(12), spotlightOpacity: 0.12)
        .contentShape(shape)
        .onTapGesture(perform: onCopy)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: hovering)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { onCopy() }
            Button(item.isPinned ? "Unpin" : "Pin") { actions?.togglePinClipboardItem(item.id) }
            Button(stackPosition != nil ? "Remove from Copy Stack" : "Add to Copy Stack") { actions?.toggleClipboardStack(item.id) }
            if case .link = item.kind, let url = URL(string: item.text) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Delete") { actions?.removeClipboardItem(item.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(item.kind.label), \(item.preview)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Copy"), onCopy)
        .accessibilityAction(named: Text(item.isPinned ? "Unpin" : "Pin")) { actions?.togglePinClipboardItem(item.id) }
        .accessibilityAction(named: Text("Delete")) { actions?.removeClipboardItem(item.id) }
    }

    @ViewBuilder
    private var kindBadge: some View {
        if case .color(_, let rgb) = item.kind {
            Circle()
                .fill(LiltStyle.accent(rgb))
                .frame(width: openSize.scale(11), height: openSize.scale(11))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
                .accessibilityHidden(true)
        } else {
            Image(systemName: item.kind.symbol)
                .font(.system(size: openSize.scale(10), weight: .semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var cardPreview: some View {
        switch item.kind {
        case .color(let hex, let rgb):
            HStack(spacing: openSize.scale(8)) {
                RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous)
                    .fill(LiltStyle.accent(rgb))
                    .frame(width: openSize.scale(26), height: openSize.scale(26))
                    .overlay(RoundedRectangle(cornerRadius: openSize.scale(6), style: .continuous).strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                Text(hex)
                    .font(.system(size: openSize.scale(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(LiltStyle.primary)
                    .lineLimit(1)
            }
        case .image:
            if let img = NSImage(contentsOfFile: item.text) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: openSize.scale(48), alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: openSize.scale(5), style: .continuous))
            } else {
                Text(item.preview)
                    .font(.system(size: openSize.scale(11), weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(3)
            }
        case .code:
            Text(item.preview)
                .font(.system(size: openSize.scale(10.5), weight: .medium, design: .monospaced))
                .foregroundStyle(LiltStyle.primary.opacity(0.92))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        case .link, .text, .file:
            Text(item.preview)
                .font(.system(size: openSize.scale(11), weight: .medium))
                .foregroundStyle(LiltStyle.primary.opacity(0.92))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
    }
}

/// Non-activating single-line search field for clipboard history.
private struct ClipboardSearchField: NSViewRepresentable {
    @Binding var text: String
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, onCancel: onCancel) }

    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.placeholderString = "Filter clips…"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(11.5), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Filter clips")
        return field
    }

    func updateNSView(_ field: FocusField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    final class FocusField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        let onCancel: () -> Void

        init(text: Binding<String>, onCancel: @escaping () -> Void) {
            _text = text
            self.onCancel = onCancel
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField {
                text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                onCancel()
                return true
            }
            return false
        }
    }
}

/// Non-activating multi-line scratchpad editor that accepts typing inside `IslandPanel` without
/// activating Lilt or stealing focus from the frontmost app until clicked.
private struct ScratchpadTextView: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let onChange: (String) -> Void
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange, onEditingChanged: onEditingChanged) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let textView = NonActivatingTextView()
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = NSColor(LiltStyle.primary)
        textView.insertionPointColor = NSColor(LiltStyle.primary)
        textView.string = text
        textView.delegate = context.coordinator
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.setAccessibilityLabel("Quick scratchpad")
        textView.onFocusChanged = { focused in context.coordinator.setEditing(focused) }
        textView.onEscape = {
            scroll.window?.makeFirstResponder(nil)
            context.coordinator.setEditing(false)
        }

        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NonActivatingTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        textView.font = .systemFont(ofSize: fontSize, weight: .regular)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.setEditing(false)
    }

    final class NonActivatingTextView: NSTextView {
        var onFocusChanged: ((Bool) -> Void)?
        var onEscape: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { onFocusChanged?(true) }
            return ok
        }

        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { onFocusChanged?(false) }
            return ok
        }

        override func cancelOperation(_ sender: Any?) {
            onEscape?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let onChange: (String) -> Void
        let onEditingChanged: (Bool) -> Void
        private var editing = false

        init(onChange: @escaping (String) -> Void, onEditingChanged: @escaping (Bool) -> Void) {
            self.onChange = onChange
            self.onEditingChanged = onEditingChanged
        }

        func setEditing(_ active: Bool) {
            guard editing != active else { return }
            editing = active
            onEditingChanged(active)
        }

        func textDidChange(_ notification: Notification) {
            if let tv = notification.object as? NSTextView {
                onChange(tv.string)
            }
        }
    }
}
