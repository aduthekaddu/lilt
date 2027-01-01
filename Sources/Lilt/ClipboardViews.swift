import AppKit
import LiltCore
import SwiftUI

/// The open clipboard page: the clips as cards, three at a time, or one note.
struct ClipboardExpanded: View {
    let content: ClipboardContent
    let width: Double
    let send: (IslandEvent) -> Void
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @LocalState private var query = ""
    @LocalState private var isSearching = false
    @LocalState private var page = 0
    @LocalState private var copied: Copied?
    /// The note that did not take an edit, because it was more than a note holds. It is said until the note changes.
    @LocalState private var fullNote: String?

    /// What was just put on the clipboard, for as long as the page says so.
    private enum Copied: Equatable {
        case clip(UUID), note
    }

    private static let cardsPerPage = 3
    private var bodyHeight: CGFloat { openSize.scale(108) }
    private var gap: CGFloat { openSize.scale(7) }

    var body: some View {
        let clips = content.filtered(query: query)
        let pages = max(1, (clips.count + Self.cardsPerPage - 1) / Self.cardsPerPage)
        let shown = min(page, pages - 1)
        VStack(alignment: .leading, spacing: openSize.scale(8)) {
            HStack(spacing: openSize.scale(6)) {
                modeSwitch
                switch content.mode {
                case .history: historyBar(clips, page: shown, pages: pages)
                case .scratchpad: notesBar
                }
            }
            .frame(height: openSize.scale(26))
            Group {
                switch content.mode {
                case .history where clips.isEmpty: emptyHistory
                case .history: cards(clips, page: shown)
                case .scratchpad: note
                }
            }
            .frame(width: width, height: bodyHeight)
            .jumpsWithReduceMotion()
        }
        .onChange(of: query) { page = 0 }
        .onChange(of: content.mode) { endSearch() }
        .onChange(of: content.scratchpad) { if fullNote != content.scratchpad { fullNote = nil } }
    }

    // MARK: - Top bar

    private var modeSwitch: some View {
        HStack(spacing: openSize.scale(2)) {
            modePill("History", .history)
            modePill("Notes", .scratchpad)
        }
        .background(alignment: content.mode == .history ? .leading : .trailing) {
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.18))
                    .frame(width: proxy.size.width / 2)
                    .frame(maxWidth: .infinity, alignment: content.mode == .history ? .leading : .trailing)
            }
        }
        .padding(openSize.scale(2))
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .jumpsWithReduceMotion()
        .animation(spring(.shift), value: content.mode)
        .fixedSize()
    }

    private func modePill(_ title: String, _ mode: ClipboardViewMode) -> some View {
        let isSelected = content.mode == mode
        return Button { actions?.setClipboardMode(mode) } label: {
            Text(title)
                .font(.system(size: openSize.scale(11), weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? LiltStyle.primary : LiltStyle.secondary)
                .frame(width: openSize.scale(56), height: openSize.scale(22))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func historyBar(_ clips: [ClipboardItem], page: Int, pages: Int) -> some View {
        if isSearching {
            ClipboardSearchField(text: $query, onSubmit: { clips.first.map(copy) }, onCancel: endSearch)
                .frame(maxWidth: .infinity, maxHeight: openSize.scale(16))
                .padding(.leading, openSize.scale(10))
                .overlay(alignment: .trailing) {
                    Button(action: endSearch) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: openSize.scale(11))).foregroundStyle(LiltStyle.secondary)
                            .frame(width: openSize.scale(24), height: openSize.scale(24))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("End search")
                }
                .frame(height: openSize.scale(24))
                .background(Capsule().fill(Color.white.opacity(0.12)))
        } else {
            Button {
                isSearching = true
                send(.editing(true))
            } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(IslandButtonStyle(size: 24))
                .help("Search your clips")
                .accessibilityLabel("Search clipboard")
                .opacity(content.items.isEmpty ? 0 : 1)
                .accessibilityHidden(content.items.isEmpty)
            if content.isUnsaved { unsaved }
            Spacer(minLength: 0)
            if !content.copyStack.isEmpty {
                Button("Copy next") { actions?.popClipboardStack() }
                    .buttonStyle(PillButtonStyle(tint: accent ?? LiltStyle.defaultAccent))
                    .fixedSize()
                    .help(content.copyStack.count == 1 ? "Copy the clip in your queue" : "Copy the next of \(content.copyStack.count) clips in your queue")
            }
            if content.removed > 0 {
                Button("Undo") { actions?.undoClipboard() }
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
            }
        }
        if pages > 1 {
            HStack(spacing: openSize.scale(4)) {
                turnButton("chevron.left", "Newer clips", to: page - 1, of: pages)
                turnButton("chevron.right", "Older clips", to: page + 1, of: pages)
            }
        }
        if !isSearching {
            let hasClips = content.items.contains { !$0.isPinned }
            Button("Clear") { actions?.clearClipboard() }
                .buttonStyle(PillButtonStyle())
                .fixedSize()
                .help("Remove every clip that is not pinned")
                .opacity(hasClips ? 1 : 0.4)
                .accessibilityHidden(!hasClips)
        }
    }

    private func turnButton(_ symbol: String, _ label: String, to page: Int, of pages: Int) -> some View {
        let isThere = (0..<pages).contains(page)
        // Past the ends it takes the press and does nothing: one that no control takes closes the island.
        return Button { if isThere { self.page = page } } label: { Image(systemName: symbol) }
            .buttonStyle(IslandButtonStyle(size: 24))
            .opacity(isThere ? 1 : 0.4)
            .help(label)
            .accessibilityLabel(label)
            .accessibilityHidden(!isThere)
    }

    private func warning(_ words: String) -> some View {
        HStack(spacing: openSize.scale(4)) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            if !words.isEmpty { Text(words) }
        }
        .font(.system(size: openSize.scale(11), weight: .semibold))
        .foregroundStyle(LiltStyle.warning)
        .lineLimit(1)
        .padding(.leading, openSize.scale(4))
    }

    private var unsaved: some View {
        ViewThatFits(in: .horizontal) {
            warning("Not saved").fixedSize()
            warning("").accessibilityElement(children: .ignore).accessibilityLabel("Not saved")
        }
        .help("Lilt cannot write to its folder. It keeps trying.")
    }

    @ViewBuilder private var notesBar: some View {
        if fullNote == content.scratchpad {
            warning("This note is full")
        } else if content.isUnsaved {
            unsaved
        } else if !content.scratchpad.isEmpty {
            Text(ScratchpadStats.summary(for: content.scratchpad))
                .font(.system(size: openSize.scale(11), weight: .medium)).monospacedDigit()
                .foregroundStyle(LiltStyle.tertiary)
                .lineLimit(1)
                .padding(.leading, openSize.scale(4))
        }
        Spacer(minLength: 0)
        if content.scratchpadUndoAvailable {
            Button("Undo") { actions?.undoScratchpad() }
                .buttonStyle(PillButtonStyle())
                .fixedSize()
        }
        Group {
            Button(copied == .note ? "Copied" : "Copy") {
                actions?.copyScratchpad()
                if !content.scratchpad.isEmpty { say(.note) }
            }
            .buttonStyle(PillButtonStyle(tint: copied == .note ? LiltStyle.charging : nil))
            .accessibilityLabel("Copy note")
            Button("Clear") { actions?.clearScratchpad() }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel("Clear note")
        }
        .fixedSize()
        .opacity(content.scratchpad.isEmpty ? 0.4 : 1)
        .accessibilityHidden(content.scratchpad.isEmpty)
    }

    // MARK: - History

    private var emptyHistory: some View {
        let isSearch = !query.isEmpty
        return VStack(spacing: openSize.scale(4)) {
            Image(systemName: isSearch ? "magnifyingglass" : "doc.on.clipboard")
                .font(.system(size: openSize.scale(18), weight: .medium))
                .foregroundStyle(LiltStyle.tertiary)
                .frame(height: openSize.scale(26))
                .accessibilityHidden(true)
            Text(isSearch ? "No clip matches" : "What you copy shows up here")
                .font(.system(size: openSize.scale(13), weight: .semibold))
                .foregroundStyle(LiltStyle.primary)
            Text(isSearch ? "Try fewer letters." : "Text, links, colours, code, files and pictures. Never passwords.")
                .font(.system(size: openSize.scale(11), weight: .medium))
                .foregroundStyle(LiltStyle.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous).fill(Color.white.opacity(0.05)))
    }

    /// One row of cards that slides under the page. Only the cards of the page and its two neighbours are
    /// there. Each has its place by its number, so a new clip pushes the others along.
    private func cards(_ clips: [ClipboardItem], page: Int) -> some View {
        let count = Self.cardsPerPage
        let cardWidth = (width - gap * CGFloat(count - 1)) / CGFloat(count)
        let first = page * count
        let near = max(0, first - count)..<min(clips.count, first + 2 * count)
        let bleed = openSize.scale(4)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(zip(near, clips[near])), id: \.1.id) { index, clip in
                let isOnPage = (first..<first + count).contains(index)
                ClipboardCard(item: clip, stackPosition: content.stackPosition(of: clip.id), isCopied: copied == .clip(clip.id),
                              size: CGSize(width: cardWidth, height: bodyHeight), onCopy: { copy(clip) }, onTurn: { turn(clip, $0) })
                    .offset(x: CGFloat(index - first) * (cardWidth + gap))
                    .allowsHitTesting(isOnPage)
                    .accessibilityHidden(!isOnPage)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(width: width, height: bodyHeight, alignment: .topLeading)
        // A card tilts and lifts a little past its place.
        .padding(bleed)
        .clipped()
        .padding(-bleed)
        .animation(spring(.content), value: first)
        .animation(spring(.content), value: clips.map(\.id))
    }

    private func copy(_ clip: ClipboardItem) {
        guard actions?.copyClipboardItem(clip.id) == true else { return }
        say(.clip(clip.id))
    }

    /// The card says Copied for what it became too: that is on the pasteboard now, and the clip stays as it was.
    private func turn(_ clip: ClipboardItem, _ turn: TextTurn) {
        guard actions?.copyTurnedClip(clip.id, turn) == true else { return NSSound.beep() }
        say(.clip(clip.id))
    }

    private func say(_ what: Copied) {
        copied = what
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            MainActor.assumeIsolated { if copied == what { copied = nil } }
        }
    }

    private func endSearch() {
        guard isSearching else { return }
        isSearching = false
        query = ""
        send(.editing(false))
    }

    private func spring(_ token: MotionToken) -> Animation {
        let spring = (motion ?? MotionSystem()).spring(token)
        return .spring(response: spring.response, dampingFraction: spring.dampingRatio)
    }

    // MARK: - Note

    private var note: some View {
        NoteEditor(text: content.scratchpad, fontSize: openSize.scale(12.5),
                   onChange: { actions?.updateScratchpad($0) },
                   onFull: {
                       fullNote = $0
                       AccessibilityNotification.Announcement("This note is full").post()
                   },
                   onEditingChanged: { send(.editing($0)) })
    }
}

/// The note with its frame, which lights up while it is written.
private struct NoteEditor: View {
    let text: String
    let fontSize: CGFloat
    let onChange: (String) -> Void
    let onFull: (String) -> Void
    let onEditingChanged: (Bool) -> Void
    @LocalState private var isEditing = false
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous)
        // The text's margin scrolls with it, and it fades there: at rest no line does.
        let margin = openSize.scale(8) + 2
        ScratchpadTextView(text: text, fontSize: fontSize, margin: margin, onChange: onChange, onFull: onFull) { editing in
            isEditing = editing
            onEditingChanged(editing)
        }
        .overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text("Jot something down. It is saved as you type.")
                    .font(.system(size: fontSize))
                    .foregroundStyle(LiltStyle.tertiary)
                    // Where the first letter goes: the text view's inset and its line padding.
                    .padding(.leading, 7)
                    .padding(.top, margin)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: margin)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: margin)
            }
        }
        .padding(.horizontal, openSize.scale(7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(Color.white.opacity(isEditing ? 0.09 : 0.06)))
        .overlay(shape.strokeBorder(Color.white.opacity(isEditing ? 0.22 : 0.07), lineWidth: 0.75))
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isEditing)
    }
}

/// What each text clip can become (`TextTurn`). A clip never changes, so it is read once, and not again each time its
/// card is drawn: a long JSON text takes a few milliseconds.
@MainActor
enum ClipTurns {
    private static var known: [UUID: [TextTurn]] = [:]

    static func of(_ item: ClipboardItem) -> [TextTurn] {
        guard item.kind.takesTurns else { return [] }
        if let turns = known[item.id] { return turns }
        // The history keeps 50 clips. What it let go of is not needed again.
        if known.count >= 200 { known.removeAll() }
        let turns = TextTurn.fitting(item.text)
        known[item.id] = turns
        return turns
    }
}

/// One clip, drawn as what it is: a colour fills its card, a picture too, a link leads with its site. A click copies it.
private struct ClipboardCard: View {
    let item: ClipboardItem
    let stackPosition: Int?
    let isCopied: Bool
    let size: CGSize
    let onCopy: () -> Void
    var onTurn: (TextTurn) -> Void = { _ in }
    @Environment(\.islandActions) private var actions
    @Environment(\.islandOpenSize) private var openSize
    @Environment(\.islandMotion) private var motion
    @Environment(\.islandAccent) private var accent
    @LocalState private var isHovering = false

    /// What the words on the card stand on.
    private var ink: Color {
        if case .color(_, let rgb) = item.kind, rgb.isLight { return .black }
        return .white
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: openSize.scale(12), style: .continuous)
        VStack(alignment: .leading, spacing: openSize.scale(4)) {
            preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .padding(openSize.scale(10))
        .frame(width: size.width, height: size.height)
        .background { ground.clipShape(shape) }
        .overlay { shape.strokeBorder(Color.white.opacity(isHovering ? 0.22 : 0.07), lineWidth: 0.75) }
        .overlay { if isCopied { confirmation(shape) } }
        .magneticSurface(maxTilt: 5, maxShift: 1.5, cornerRadius: openSize.scale(12), spotlightOpacity: 0.12)
        .contentShape(shape)
        .onTapGesture(perform: onCopy)
        .animation(.easeOut(duration: (motion ?? MotionSystem()).hoverDuration), value: isHovering)
        .animation(.easeOut(duration: 0.14), value: isCopied)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Copy", action: onCopy)
            Button(item.isPinned ? "Unpin" : "Pin", action: togglePin)
            Button(stackPosition != nil ? "Remove from Queue" : "Add to Queue", action: toggleStack)
            if case .link = item.kind, let url = URL(string: item.text) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            if case .image = item.kind {
                Button(FileTransformKind.copyText.title) { actions?.transformShelfItems(.copyText, [URL(fileURLWithPath: item.text)]) }
            }
            if case .file = item.kind {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.text)]) }
            }
            let turns = ClipTurns.of(item)
            if !turns.isEmpty {
                Divider()
                ForEach(turns, id: \.self) { turn in Button(turn.title) { onTurn(turn) } }
            }
            Divider()
            Button("Delete", action: delete)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.spokenName))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onCopy)
        .accessibilityAction(named: Text(item.isPinned ? "Unpin" : "Pin"), togglePin)
        .accessibilityAction(named: Text(stackPosition != nil ? "Remove from queue" : "Add to queue"), toggleStack)
        .accessibilityActions {
            ForEach(ClipTurns.of(item), id: \.self) { turn in Button(turn.title) { onTurn(turn) } }
        }
        .accessibilityAction(named: Text("Delete"), delete)
    }

    private func togglePin() { actions?.togglePinClipboardItem(item.id) }
    private func toggleStack() { actions?.toggleClipboardStack(item.id) }
    private func delete() { actions?.removeClipboardItem(item.id) }

    // MARK: - What it is

    @ViewBuilder private var ground: some View {
        switch item.kind {
        case .color(_, let rgb):
            LiltStyle.accent(rgb).overlay(LinearGradient(colors: [.white.opacity(0.14), .clear, .black.opacity(0.14)], startPoint: .top, endPoint: .bottom))
        case .image:
            Color.white.opacity(0.08)
                .overlay { ClipPicture(path: item.text, side: size.width * 1.3) }
                .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.65), location: 1)], startPoint: .top, endPoint: .bottom))
        case .text, .link, .code, .file:
            Color.white.opacity(isHovering ? 0.13 : 0.08)
        }
    }

    @ViewBuilder private var preview: some View {
        switch item.kind {
        case .color(let hex, _):
            Text(hex)
                .font(.system(size: openSize.scale(15), weight: .bold, design: .monospaced))
                .foregroundStyle(ink.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        case .image:
            Color.clear
        case .link(let host):
            VStack(alignment: .leading, spacing: openSize.scale(3)) {
                Text(host)
                    .font(.system(size: openSize.scale(12.5), weight: .semibold))
                    .foregroundStyle(LiltStyle.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(ClipboardClassifier.linkPath(item.text))
                    .font(.system(size: openSize.scale(10.5), weight: .medium))
                    .foregroundStyle(LiltStyle.secondary)
                    .lineLimit(3)
            }
        case .code:
            Text(ClipboardClassifier.codeLines(item.text, limit: 5).joined(separator: "\n"))
                .font(.system(size: openSize.scale(9.5), weight: .medium, design: .monospaced))
                .foregroundStyle(LiltStyle.primary.opacity(0.88))
                // Each line is cut where the card ends, as in an editor, and none is broken.
                .fixedSize()
                .frame(width: size.width - openSize.scale(20), alignment: .topLeading)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
        case .file(let name, _):
            VStack(alignment: .leading, spacing: openSize.scale(5)) {
                PathIcon(path: item.text, side: openSize.scale(32))
                Text(name)
                    .font(.system(size: openSize.scale(11), weight: .medium))
                    .foregroundStyle(LiltStyle.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        case .text:
            Text(item.preview)
                .font(.system(size: openSize.scale(11.5), weight: .medium))
                .foregroundStyle(LiltStyle.primary.opacity(0.92))
                .lineLimit(4)
                .multilineTextAlignment(.leading)
        }
    }

    // MARK: - Where it came from, and what can be done with it

    private var footer: some View {
        HStack(spacing: openSize.scale(5)) {
            if let bundleID = item.sourceBundleID {
                AppIcon(bundleID: bundleID, side: openSize.scale(14))
            }
            Text(ClipAge.words(from: item.copiedAt, to: .now))
                .font(.system(size: openSize.scale(10), weight: .medium)).monospacedDigit()
                .foregroundStyle(ink.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 0)
            if isHovering {
                HStack(spacing: 0) {
                    footerButton(stackPosition != nil ? "text.badge.minus" : "text.badge.plus",
                                 stackPosition != nil ? "Remove from the queue" : "Queue it: Copy next goes through the queue in order", toggleStack)
                    footerButton(item.isPinned ? "pin.slash.fill" : "pin.fill", item.isPinned ? "Unpin" : "Pin it: Clear leaves it", togglePin)
                    footerButton("trash.fill", "Delete", delete)
                }
                .padding(.trailing, openSize.scale(-4))
            } else {
                if let stackPosition {
                    Text("\(stackPosition)")
                        .font(.system(size: openSize.scale(9.5), weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: openSize.scale(15), minHeight: openSize.scale(15))
                        .background(Capsule().fill(accent ?? LiltStyle.defaultAccent))
                }
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: openSize.scale(9.5), weight: .semibold))
                        .foregroundStyle(ink.opacity(0.7))
                }
            }
        }
        .frame(height: openSize.scale(15))
    }

    private func footerButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(CardButtonStyle(ink: ink))
            .help(help)
    }

    private func confirmation(_ shape: RoundedRectangle) -> some View {
        shape.fill(Color.black.opacity(0.72))
            .overlay {
                Label("Copied", systemImage: "checkmark")
                    .font(.system(size: openSize.scale(12), weight: .semibold, design: .rounded))
                    .foregroundStyle(LiltStyle.charging)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

/// A small symbol on a card that brightens under the pointer.
private struct CardButtonStyle: ButtonStyle {
    let ink: Color

    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, ink: ink) }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let ink: Color
        @LocalState private var isHovering = false
        @Environment(\.islandOpenSize) private var openSize

        var body: some View {
            configuration.label
                .font(.system(size: openSize.scale(10), weight: .semibold))
                .foregroundStyle(ink.opacity(isHovering ? 1 : 0.6))
                .frame(width: openSize.scale(21), height: openSize.scale(21))
                .background(Circle().fill(ink.opacity(isHovering ? 0.16 : 0)))
                .contentShape(Rectangle())
                .modifier(PressDip(isPressed: configuration.isPressed, scale: 0.85))
                .onHover { isHovering = $0 }
        }
    }
}

/// A copied picture, filling the card.
private struct ClipPicture: View {
    let path: String
    let side: CGFloat
    @LocalState private var picture: NSImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let key = ThumbnailKey(path: path, side: side, scale: displayScale)
        Color.clear
            .overlay {
                if let picture = picture ?? ShelfThumbnails.shared.peek(key) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.15), value: picture == nil)
            .task(id: key) { picture = await ShelfThumbnails.shared.thumbnail(for: key, side: side, scale: displayScale) ?? picture }
    }
}

/// The icon Finder shows for a path.
private struct PathIcon: View {
    let path: String
    let side: CGFloat
    @LocalState private var icon: NSImage?

    var body: some View {
        Group {
            if let icon = icon ?? FileIconCache.shared.cached(path) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                // The file is gone, or its icon is still read.
                Image(systemName: "doc.fill").resizable().aspectRatio(contentMode: .fit).foregroundStyle(LiltStyle.tertiary).padding(side * 0.1)
            }
        }
        .frame(width: side, height: side)
        .task(id: path) { icon = await FileIconCache.shared.icon(for: path) }
        .accessibilityHidden(true)
    }
}

private struct AppIcon: View {
    let bundleID: String
    let side: CGFloat
    @LocalState private var path: String?

    var body: some View {
        Color.clear.frame(width: side, height: side)
            .overlay { if let path { PathIcon(path: path, side: side) } }
            .task(id: bundleID) { path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path }
    }
}

/// Non-activating single-line search field for clipboard history.
private struct ClipboardSearchField: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.placeholderString = "Search your clips"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: context.environment.islandOpenSize.scale(11.5), weight: .medium)
        field.textColor = NSColor(LiltStyle.primary)
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search your clips")
        return field
    }

    func updateNSView(_ field: FocusField, context: Context) {
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onCancel = onCancel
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
        var onSubmit: () -> Void = {}
        var onCancel: () -> Void = {}

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField {
                text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): onCancel()
            // The first match, and the field keeps the keyboard.
            case #selector(NSResponder.insertNewline(_:)): onSubmit()
            default: return false
            }
            return true
        }
    }
}

/// Non-activating multi-line scratchpad editor that accepts typing inside `IslandPanel` without
/// activating Lilt or stealing focus from the frontmost app until clicked.
private struct ScratchpadTextView: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let margin: CGFloat
    let onChange: (String) -> Void
    let onFull: (String) -> Void
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange, onFull: onFull, onEditingChanged: onEditingChanged) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none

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
        textView.setAccessibilityLabel("Note")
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
        textView.textContainerInset = NSSize(width: 2, height: margin)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.setEditing(false)
    }

    final class NonActivatingTextView: NSTextView {
        var onFocusChanged: ((Bool) -> Void)?
        var onEscape: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            // Undo takes back what was typed this time, or one line of it, and not the whole note.
            breakUndoCoalescing()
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
        let onFull: (String) -> Void
        let onEditingChanged: (Bool) -> Void
        private var editing = false

        init(onChange: @escaping (String) -> Void, onFull: @escaping (String) -> Void, onEditingChanged: @escaping (Bool) -> Void) {
            self.onChange = onChange
            self.onFull = onFull
            self.onEditingChanged = onEditingChanged
        }

        func setEditing(_ active: Bool) {
            guard editing != active else { return }
            editing = active
            onEditingChanged(active)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let replacementString else { return true }
            let length = textView.string.utf16.count
            let fits = ClipboardContent.noteMayGrow(from: length, to: length - range.length + replacementString.utf16.count)
            if !fits { onFull(textView.string) }
            return fits
        }

        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            onChange(text.string)
            let end = text.selectedRange().location
            if end > 0, end <= text.string.utf16.count, (text.string as NSString).character(at: end - 1) == 10 { text.breakUndoCoalescing() }
        }
    }
}
