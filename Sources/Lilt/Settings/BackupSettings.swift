import AppKit
import LiltCore
import SwiftUI
import UniformTypeIdentifiers

/// What the user changed, and all settings as a file.
struct BackupSettings: View {
    let preferences: Preferences
    let state: SettingsState
    private var files: Files { state.files }

    /// What the last import or reset did, and the settings from before it.
    struct Outcome {
        var words: String
        var isProblem = false
        var before: SettingsBackup?
    }

    var body: some View {
        let changed = preferences.changedEntries.filter { SettingsItem.withID($0.key)?.isHere == true }
        Form {
            Section {
                HStack {
                    Button("Export Settings…", action: exportFile)
                    Button("Import Settings…", action: importFile)
                    Spacer()
                    if files.isBusy { ProgressView().controlSize(.small) }
                }
                .disabled(files.isBusy)
                .item("backup")
                if let outcome = files.outcome {
                    HStack(alignment: .firstTextBaseline) {
                        Label(outcome.words, systemImage: outcome.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(outcome.isProblem ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if let before = outcome.before, !before.settings.isEmpty {
                            Button("Undo") {
                                preferences.restore(before)
                                files.show(nil)
                            }
                        }
                    }
                }
            } footer: {
                note("One readable file with every setting on these pages, for another Mac or for safe keeping. Your files, clips and notes are not in it.")
            }
            Section {
                if changed.isEmpty {
                    Text("Everything is as Lilt came.").foregroundStyle(.secondary)
                }
                ForEach(changed, id: \.key) { entry in
                    ChangedSetting(preferences: preferences, entry: entry) { state.show(entry.key) } reset: {
                        reset([entry], words: "“\(SettingsItem.withID(entry.key)?.title ?? entry.key)” is as Lilt came.")
                    }
                }
            } header: {
                HStack {
                    Text("What you changed")
                    Spacer()
                    if !changed.isEmpty {
                        Button("Reset All") { reset(changed, words: "Every setting is as Lilt came.") }
                            .buttonStyle(.link)
                            .font(.callout)
                    }
                }
            } footer: {
                note("Click a setting to go to it.")
            }
        }
        .onDisappear { if !files.isBusy { files.show(nil) } }
    }

    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private func note(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private func reset(_ entries: [Preferences.Entry], words: String) {
        files.show(Outcome(words: words, before: preferences.reset(entries)))
    }

    private func exportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Lilt Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        files.save(preferences.backup(app: Self.version), to: url)
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        files.load(url, into: preferences)
    }

    /// Only the most recent request may change the settings or the message on this page.
    @MainActor @Observable
    final class Files {
        private(set) var outcome: Outcome?
        private var request: Task<Void, Never>?
        var isBusy: Bool { request != nil }

        func show(_ result: Outcome?) {
            request?.cancel()
            request = nil
            outcome = result
        }

        @discardableResult
        func save(_ backup: SettingsBackup, to url: URL) -> Task<Void, Never> {
            start {
                try backup.data().write(to: url, options: .atomic)
                return url.lastPathComponent
            } finished: { name in
                Outcome(words: "Saved as “\(name)”.")
            }
        }

        @discardableResult
        func load(_ url: URL, into preferences: Preferences) -> Task<Void, Never> {
            start {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                return try SettingsBackup(data: file.read(upToCount: SettingsBackup.mostBytes + 1) ?? Data())
            } finished: { backup in
                let restored = preferences.restore(backup)
                return Outcome(words: BackupSettings.words(for: restored), before: restored.before)
            }
        }

        /// A slow volume may keep the file call blocked even after a new request replaces it.
        private func start<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value,
                                            finished: @escaping @MainActor (Value) -> Outcome) -> Task<Void, Never> {
            show(nil)
            let task = Task { [weak self] in
                let result: Result<Value, Error> = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(returning: Result { try work() })
                    }
                }
                guard !Task.isCancelled, let self else { return }
                request = nil
                switch result {
                case .success(let value):
                    outcome = finished(value)
                case .failure(let error):
                    let message: String
                    if let problem = error as? SettingsBackup.Problem {
                        switch problem {
                        case .tooLarge: message = "These settings are too large to save in a Lilt settings file."
                        case .tooNew: message = "A newer Lilt wrote this file. Update Lilt to use it."
                        case .notLilt: message = "This is not a file with Lilt's settings."
                        }
                    } else {
                        message = error.localizedDescription
                    }
                    outcome = Outcome(words: message, isProblem: true)
                }
            }
            request = task
            return task
        }
    }

    static func words(for restored: Preferences.Restored) -> String {
        let taken = restored.count == 1 ? "1 setting imported." : "\(restored.count) settings imported."
        switch restored.leftOut.count {
        case 0: return taken
        case 1: return taken + " This version of Lilt has no use for 1 more."
        default: return taken + " This version of Lilt has no use for \(restored.leftOut.count) more."
        }
    }
}

/// One setting that is not as Lilt came with it: where it is, what it is now, and the way back.
private struct ChangedSetting: View {
    let preferences: Preferences
    let entry: Preferences.Entry
    let go: () -> Void
    let reset: () -> Void

    var body: some View {
        let item = SettingsItem.withID(entry.key)
        HStack(spacing: 10) {
            Button(action: go) {
                HStack(spacing: 10) {
                    if let page = item?.page { SettingsIcon(symbol: page.symbol, color: page.color) }
                    Text(item?.title ?? entry.key).layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(words).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: reset) { Image(systemName: "arrow.uturn.backward.circle.fill") }
                .buttonStyle(.borderless)
                .help("Back to how Lilt came")
                .accessibilityLabel(Text("Reset \(item?.title ?? entry.key)"))
        }
        .lineLimit(1)
    }

    /// What it is now, as its own control says it.
    private var words: String {
        switch entry.read(preferences) {
        case .flag(let isOn): isOn ? "On" : "Off"
        case .number(let number):
            switch Preferences.Key(rawValue: entry.key) {
            case .pausedLinger: MediaSettings.name(ofLinger: number)
            case .soundVolume, .soundscapeVolume: number.formatted(.percent.precision(.fractionLength(0)))
            default: String(format: "%.2f s", number)
            }
        case .text(let text):
            switch text {
            case "ticked": "Efficient"
            case AccentMode.fixed.rawValue: "Fixed color"
            case _ where entry.key == Preferences.Key.focusSoundscape.rawValue: FocusSoundscape(rawValue: text)?.title ?? text
            default: IslandShortcut(stored: text)?.title ?? text.prefix(1).uppercased() + text.dropFirst()
            }
        case .list(let list): names(list).isEmpty ? "None" : names(list).joined(separator: ", ")
        }
    }

    private func names(_ stored: [String]) -> [String] {
        let toolbox = preferences.toolbox
        return switch entry.key {
        case Toolbox.orderKey: toolbox.pageList.map(\.title)
        case Toolbox.hiddenKey: toolbox.pageList.filter(toolbox.hidden.contains).map(\.title)
        case Toolbox.toolsKey: toolbox.chosenTools.map(\.title)
        default: stored.map(MediaSettings.name(ofApp:))
        }
    }
}
