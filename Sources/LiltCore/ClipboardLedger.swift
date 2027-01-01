import Foundation

/// Which tab is active on the open Clipboard and Scratchpad page.
public enum ClipboardViewMode: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
    case history
    case scratchpad
}

/// Detected semantic kind of a captured clipboard entry.
public enum ClipboardItemKind: Equatable, Hashable, Sendable, Codable {
    case text
    case link(host: String)
    case color(hex: String, color: ActivityColor)
    case code(languageHint: String?)
    case image(pixelWidth: Int, pixelHeight: Int)
    case file(name: String, isDirectory: Bool)

    public var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "globe"
        case .color: "paintpalette.fill"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .image: "photo"
        case .file(_, let isDirectory): isDirectory ? "folder.fill" : "doc.fill"
        }
    }

    public var label: String {
        switch self {
        case .text: "Text"
        case .link(let host): host
        case .color(let hex, _): hex
        case .code(let hint): hint ?? "Code"
        case .image(let w, let h): w > 0 && h > 0 ? "\(w)x\(h)" : "Image"
        case .file(_, let isDirectory): isDirectory ? "Folder" : "File"
        }
    }
}

/// One captured clipboard entry kept in Lilt's local history.
public struct ClipboardItem: Equatable, Hashable, Sendable, Codable, Identifiable {
    public var id: UUID
    public var kind: ClipboardItemKind
    /// Full text payload, URL string, color string, or file/cached image path.
    public var text: String
    /// Trimmed short preview shown on the card.
    public var preview: String
    public var sourceApp: String?
    public var sourceBundleID: String?
    public var copiedAt: Date
    public var isPinned: Bool
    /// Content digest (such as SHA-256 hex for images) used to deduplicate copies across distinct cached file paths.
    public var contentHash: String?

    /// What VoiceOver reads: what kind of clip it is, and what is in it, each once.
    public var spokenName: String {
        switch kind {
        case .image: preview
        case .color(let hex, _): "Colour \(hex)"
        case .text, .link, .code, .file: "\(kind.label), \(preview)"
        }
    }

    public init(id: UUID = UUID(), kind: ClipboardItemKind, text: String, preview: String? = nil,
                sourceApp: String? = nil, sourceBundleID: String? = nil, copiedAt: Date,
                isPinned: Bool = false, contentHash: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.preview = preview ?? ClipboardClassifier.makePreview(text)
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.copiedAt = copiedAt
        self.isPinned = isPinned
        self.contentHash = contentHash
    }

    /// Key used to deduplicate repeated copies of the same value.
    public var dedupeKey: String {
        switch kind {
        case .image: "image:\(contentHash ?? text)"
        case .file: "file:\(text)"
        case .color(let hex, _): "color:\(hex.uppercased())"
        case .link: "link:\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .code, .text: "text:\(text)"
        }
    }

    /// Cached image path when this item references a PNG stored in Lilt's clipboard cache.
    public var cachedImagePath: String? {
        if case .image = kind { return text }
        return nil
    }
}

/// Live state published by `ClipboardSource` into the island model.
public struct ClipboardContent: Equatable, Sendable {
    /// Pinned items first (newest first), then unpinned items (newest first).
    public var items: [ClipboardItem]
    /// FIFO paste queue (Copy Stack) of item IDs still present in `items`.
    public var copyStack: [UUID]
    /// How many removed items Undo would restore right now.
    public var removed: Int
    /// Auto-saved quick scratchpad text.
    public var scratchpad: String
    /// Whether Undo can restore a recently cleared scratchpad.
    public var scratchpadUndoAvailable: Bool
    /// Active tab on the open page.
    public var mode: ClipboardViewMode
    /// Something here is not on disk, and would be gone if Lilt quit now.
    public var isUnsaved: Bool

    public static let maximumItems = 50
    /// What a note and a clip may hold, in UTF-16 units. Neither is ever cut: an edit that goes past it
    /// is not taken, and a longer clip is not kept.
    public static let maximumNoteLength = 50_000
    public static let maximumClipLength = 200_000

    public init(items: [ClipboardItem] = [], copyStack: [UUID] = [], removed: Int = 0,
                scratchpad: String = "", scratchpadUndoAvailable: Bool = false, mode: ClipboardViewMode = .history,
                isUnsaved: Bool = false) {
        self.items = items
        self.copyStack = copyStack
        self.removed = removed
        self.scratchpad = scratchpad
        self.scratchpadUndoAvailable = scratchpadUndoAvailable
        self.mode = mode
        self.isUnsaved = isUnsaved
    }

    /// Whether a note may become `length` long. One that is already too long can still get shorter.
    public static func noteMayGrow(from current: Int, to length: Int) -> Bool {
        length <= max(maximumNoteLength, current)
    }

    /// Case-insensitive substring filter across preview, full text, source app, and kind label.
    public func filtered(query: String) -> [ClipboardItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let needle = trimmed.lowercased()
        return items.filter { item in
            item.preview.lowercased().contains(needle)
                || item.text.lowercased().contains(needle)
                || (item.sourceApp?.lowercased().contains(needle) ?? false)
                || item.kind.label.lowercased().contains(needle)
        }
    }

    public func stackPosition(of id: UUID) -> Int? {
        copyStack.firstIndex(of: id).map { $0 + 1 }
    }

    public var summary: String {
        if items.isEmpty { return "Clipboard empty" }
        let pinnedCount = items.filter(\.isPinned).count
        let base = items.count == 1 ? "1 clip" : "\(items.count) clips"
        return pinnedCount > 0 ? "\(base) · \(pinnedCount) pinned" : base
    }
}

/// Pure text classification into Color, Link, Code, or plain Text.
public enum ClipboardClassifier {
    public static func classify(text: String) -> ClipboardItemKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let (hex, color) = parseColor(trimmed) {
            return .color(hex: hex, color: color)
        }
        if !trimmed.contains("\n"), let host = parseWebHost(trimmed) {
            return .link(host: host)
        }
        if let hint = detectCodeLanguage(trimmed) {
            return .code(languageHint: hint)
        }
        return .text
    }

    /// What follows the site in a link: "/design/typography". The link itself when nothing does.
    public static func linkPath(_ link: String) -> String {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return link }
        let path = parts.path + (parts.query.map { "?" + $0 } ?? "")
        return path.isEmpty || path == "/" ? link : path
    }

    /// The first lines of a piece of code that have anything on them, moved left by what they all begin with.
    public static func codeLines(_ text: String, limit: Int) -> [String] {
        // Enough for these lines: a clip can be a whole log.
        let lines = text.prefix(4_000).replacingOccurrences(of: "\t", with: "    ").split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }.prefix(limit)
        let indent = lines.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return lines.map { String($0.dropFirst(indent).prefix(80)) }
    }

    public static func makePreview(_ text: String, maxLength: Int = 120) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(max(1, maxLength - 1))) + "…"
    }

    /// Parses `#RGB`, `#RRGGBB`, `#RRGGBBAA`, or `rgb(r, g, b)`.
    public static func parseColor(_ text: String) -> (hex: String, color: ActivityColor)? {
        guard !text.isEmpty, text.count <= 32 else { return nil }
        if text.hasPrefix("#") {
            let digits = String(text.dropFirst())
            if digits.count == 3, let val = UInt32(digits, radix: 16) {
                let r = ((val >> 8) & 0xF) * 17
                let g = ((val >> 4) & 0xF) * 17
                let b = (val & 0xF) * 17
                let color = ActivityColor(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
                return (color.hex, color)
            }
            if digits.count == 6, let color = ActivityColor(hex: digits) {
                return (color.hex, color)
            }
            if digits.count == 8, let color = ActivityColor(hex: String(digits.prefix(6))) {
                return ("#\(digits.uppercased())", color)
            }
            return nil
        }
        let lower = text.lowercased()
        if lower.hasPrefix("rgb("), lower.hasSuffix(")") {
            let inner = lower.dropFirst(4).dropLast()
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3,
                  let r = Int(parts[0]), let g = Int(parts[1]), let b = Int(parts[2]),
                  (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else { return nil }
            let color = ActivityColor(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
            return (color.hex, color)
        }
        return nil
    }

    public static func parseWebHost(_ text: String) -> String? {
        guard !text.contains(where: \.isWhitespace),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public static func detectCodeLanguage(_ text: String) -> String? {
        guard text.count >= 12 else { return nil }
        // Single-line or multi-line JSON objects/arrays.
        if (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")) {
            if let data = text.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return "JSON"
            }
        }
        let lines = text.split(whereSeparator: \.isNewline)
        let hasNewlines = lines.count >= 2
        if text.hasPrefix("curl ") || text.hasPrefix("git ") || text.hasPrefix("docker ")
            || text.hasPrefix("swift ") || text.hasPrefix("npm ") || text.hasPrefix("brew ")
            || text.hasPrefix("ssh ") || (text.contains(" | ") && !hasNewlines && text.contains("-")) {
            return "Shell"
        }
        guard hasNewlines else { return nil }
        if text.contains("import SwiftUI") || text.contains("import Foundation") || text.contains("func ") && text.contains("->") {
            return "Swift"
        }
        if text.contains("def ") && text.contains(":") && (text.contains("return ") || text.contains("import ")) {
            return "Python"
        }
        if (text.contains("const ") || text.contains("function ") || text.contains("export ")) && (text.contains("{") || text.contains("=>")) {
            return "JS"
        }
        let normalizedSQL = text.uppercased()
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        if normalizedSQL.contains("SELECT ") && normalizedSQL.contains(" FROM ") {
            return "SQL"
        }
        let codeSignals = ["{", "}", "=>", "->", "::", "==", "!=", "();", "</"]
        let hits = codeSignals.filter { text.contains($0) }.count
        return hits >= 2 ? "Code" : nil
    }
}

/// Privacy rules that prevent passwords and transient secrets from entering clipboard history.
public enum ClipboardFilter {
    public static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping",
        "Pasteboard generator type",
    ]

    public static let defaultIgnoredBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.lastpass.LastPass",
        "com.dashlane.Dashlane",
    ]

    public static func shouldIgnore(pasteboardTypes: Set<String>, sourceBundleID: String?,
                                    ignoredBundleIDs: Set<String> = defaultIgnoredBundleIDs) -> Bool {
        if !pasteboardTypes.isDisjoint(with: concealedPasteboardTypes) { return true }
        if let bundle = sourceBundleID, ignoredBundleIDs.contains(bundle) { return true }
        return false
    }
}

/// How long ago a clip was copied, in as few letters as a card has room for.
public enum ClipAge {
    public static func words(from copied: Date, to now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(copied)) / 60)
        return switch minutes {
        case 0: "now"
        case ..<60: "\(minutes) min"
        case ..<(24 * 60): "\(minutes / 60) h"
        default: "\(minutes / (24 * 60)) d"
        }
    }
}

/// Word and character counters for the quick scratchpad.
public enum ScratchpadStats {
    public static func measure(_ text: String) -> (words: Int, characters: Int, lines: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, 0, 0) }
        let words = trimmed.split(whereSeparator: \.isWhitespace).count
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        return (words, text.count, lines)
    }

    public static func summary(for text: String) -> String {
        let stats = measure(text)
        guard stats.words > 0 else { return "Quick note" }
        return stats.words == 1 ? "1 word" : "\(stats.words) words"
    }
}

public enum ClipboardEvent: Equatable, Sendable {
    case launch(items: [ClipboardItem], scratchpad: String)
    case captured(ClipboardItem)
    case copy(UUID)
    case togglePin(UUID)
    case remove(UUID)
    case clearUnpinned
    case undo
    case undoExpired(number: Int)
    case toggleStack(UUID)
    case popStack
    case clearStack
    case setMode(ClipboardViewMode)
    case updateScratchpad(String)
    case clearScratchpad
    case undoScratchpad
    /// Whether the last history and note this asked to save are on disk.
    case saved(Bool)
}

public enum ClipboardEffect: Equatable, Sendable {
    case publish(ClipboardContent)
    case saveItems([ClipboardItem])
    case saveScratchpad(String)
    case copyToPasteboard(ClipboardItem)
    case expireUndo(number: Int, after: TimeInterval)
    /// Pictures that nothing here names any more. It comes after `saveItems`: until the saved history has
    /// let go of them too, a restart would look for them.
    case discardImagePaths([String])
}

/// Pure reducer for Clipboard History, Copy Stack, and Quick Scratchpad.
public struct ClipboardLedger: Sendable {
    public private(set) var items: [ClipboardItem] = []
    public private(set) var copyStack: [UUID] = []
    public private(set) var scratchpad = ""
    public private(set) var mode: ClipboardViewMode = .history
    private var undo = UndoOffer<[ClipboardItem]>()
    private var clearedScratchpad: String?
    private var persistedItems: [ClipboardItem] = []
    private var persistedScratchpad = ""
    private var isUnsaved = false

    public init() {}

    public var content: ClipboardContent {
        ClipboardContent(
            items: ordered(items),
            copyStack: copyStack,
            removed: undo.removed?.count ?? 0,
            scratchpad: scratchpad,
            scratchpadUndoAvailable: clearedScratchpad != nil,
            mode: mode,
            isUnsaved: isUnsaved
        )
    }

    /// Every cached image path currently retained in history or awaiting undo.
    public var retainedImagePaths: Set<String> {
        let live = items.compactMap(\.cachedImagePath)
        let offered = (undo.removed ?? []).compactMap(\.cachedImagePath)
        return Set(live + offered)
    }

    public mutating func reduce(_ event: ClipboardEvent, now: Date) -> [ClipboardEffect] {
        var beforeRetained = retainedImagePaths
        if case .captured(let incoming) = event, let incomingPath = incoming.cachedImagePath {
            beforeRetained.insert(incomingPath)
        }
        let beforeContent = content
        var effects: [ClipboardEffect] = []

        switch event {
        case .launch(let savedItems, let savedScratchpad):
            items = trim(ordered(savedItems))
            persistedItems = items
            scratchpad = savedScratchpad
            persistedScratchpad = scratchpad
            copyStack = []
            effects.append(.publish(content))
            return effects

        case .captured(var incoming):
            if let existingIndex = items.firstIndex(where: { $0.dedupeKey == incoming.dedupeKey }) {
                let existing = items.remove(at: existingIndex)
                incoming.id = existing.id
                incoming.isPinned = existing.isPinned
                incoming.copiedAt = now
                items.insert(incoming, at: 0)
            } else {
                incoming.copiedAt = now
                items.insert(incoming, at: 0)
            }
            items = trim(ordered(items))
            reconcileStack()

        case .copy(let id):
            if let item = items.first(where: { $0.id == id }) {
                effects.append(.copyToPasteboard(item))
            }

        case .togglePin(let id):
            guard let idx = items.firstIndex(where: { $0.id == id }) else { break }
            items[idx].isPinned.toggle()
            items = ordered(items)

        case .remove(let id):
            guard let idx = items.firstIndex(where: { $0.id == id }) else { break }
            let removed = items.remove(at: idx)
            undo.offer([removed])
            reconcileStack()
            effects.append(.expireUndo(number: undo.number, after: undo.duration))

        case .clearUnpinned:
            let removable = items.filter { !$0.isPinned }
            guard !removable.isEmpty else { break }
            items.removeAll { !$0.isPinned }
            undo.offer(removable)
            reconcileStack()
            effects.append(.expireUndo(number: undo.number, after: undo.duration))

        case .undo:
            guard let restored = undo.take() else { break }
            var merged = items
            for item in restored {
                // Copied again meanwhile: that one stays, with the pin of the one that comes back.
                if let index = merged.firstIndex(where: { $0.dedupeKey == item.dedupeKey }) {
                    if item.isPinned { merged[index].isPinned = true }
                } else {
                    merged.append(item)
                }
            }
            items = trim(ordered(merged))

        case .undoExpired(let number):
            _ = undo.expire(number)

        case .toggleStack(let id):
            guard items.contains(where: { $0.id == id }) else { break }
            if let existing = copyStack.firstIndex(of: id) {
                copyStack.remove(at: existing)
            } else {
                copyStack.append(id)
            }

        case .popStack:
            reconcileStack()
            guard !copyStack.isEmpty else { break }
            let nextID = copyStack.removeFirst()
            if let item = items.first(where: { $0.id == nextID }) {
                effects.append(.copyToPasteboard(item))
            }

        case .clearStack:
            copyStack.removeAll()

        case .setMode(let newMode):
            mode = newMode

        case .updateScratchpad(let text):
            guard ClipboardContent.noteMayGrow(from: scratchpad.utf16.count, to: text.utf16.count) else { break }
            if !text.isEmpty { clearedScratchpad = nil }
            scratchpad = text

        case .clearScratchpad:
            guard !scratchpad.isEmpty else { break }
            clearedScratchpad = scratchpad
            scratchpad = ""

        case .undoScratchpad:
            guard let previous = clearedScratchpad else { break }
            scratchpad = previous
            clearedScratchpad = nil

        case .saved(let isSaved):
            isUnsaved = !isSaved
        }

        let orderedItems = ordered(items)
        if orderedItems != persistedItems {
            persistedItems = orderedItems
            effects.append(.saveItems(orderedItems))
        }
        let discarded = beforeRetained.subtracting(retainedImagePaths)
        if !discarded.isEmpty {
            effects.append(.discardImagePaths(discarded.sorted()))
        }
        if scratchpad != persistedScratchpad {
            persistedScratchpad = scratchpad
            effects.append(.saveScratchpad(scratchpad))
        }
        let updated = content
        if updated != beforeContent {
            effects.append(.publish(updated))
        }
        return effects
    }

    private func ordered(_ list: [ClipboardItem]) -> [ClipboardItem] {
        list.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.copiedAt != b.copiedAt { return a.copiedAt > b.copiedAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    /// The pins, and the newest of the others in the places they leave. Undo can bring back one pin more
    /// than there are places.
    private func trim(_ list: [ClipboardItem]) -> [ClipboardItem] {
        let pinned = list.filter(\.isPinned)
        let unpinned = list.filter { !$0.isPinned }
        return pinned + unpinned.prefix(max(0, ClipboardContent.maximumItems - pinned.count))
    }

    private mutating func reconcileStack() {
        let valid = Set(items.map(\.id))
        copyStack.removeAll { !valid.contains($0) }
    }
}
