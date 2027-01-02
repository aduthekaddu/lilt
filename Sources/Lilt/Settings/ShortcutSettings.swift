import LiltCore
import SwiftUI

/// The keys that work in every app, one row for each thing they can do.
struct ShortcutSettings: View {
    @Bindable var preferences: Preferences
    let hotKeys: HotKeys

    var body: some View {
        Form {
            Section {
                row(.island)
                row(.line)
            } footer: {
                note("They work in every app. They do nothing after you choose Hide Island, or in a fullscreen app if you hide activities there.")
            }
            Section {
                ForEach(ShortcutAction.allCases.filter { ![.island, .line].contains($0) }, id: \.self) { row($0) }
            } header: {
                Text("Straight to a page")
            } footer: {
                note("The same keys again close the island. Stay Awake turns on for an hour, or off.")
            }
        }
        .onDisappear { hotKeys.stopRecording() }
    }

    private func row(_ action: ShortcutAction) -> some View { ShortcutRow(preferences: preferences, hotKeys: hotKeys, action: action).item(action.key) }

    private func note(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// What a shortcut does, its keys, and what there is to say about them.
struct ShortcutRow: View {
    @Bindable var preferences: Preferences
    let hotKeys: HotKeys
    let action: ShortcutAction

    var body: some View {
        let key = hotKeys[action], isOn = action.part.map { preferences[$0] } ?? true
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                SettingsIcon(symbol: action.symbol, color: action.color, size: 24).saturation(isOn ? 1 : 0).opacity(isOn ? 1 : 0.55)
                Text(action.title).foregroundStyle(isOn ? .primary : .secondary)
                Spacer(minLength: 8)
                ShortcutRecorder(purpose: action.title, shortcut: $preferences.shortcuts[action], hotKey: key)
            }
            if let words = words(isOn: isOn) {
                Label(words.text, systemImage: words.isProblem ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(words.isProblem ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 34)
            }
        }
        .padding(.vertical, 1)
    }

    private struct Words {
        var isProblem: Bool
        var text: String

        init(_ isProblem: Bool, _ text: String) { (self.isProblem, self.text) = (isProblem, text) }
    }

    /// What to say below a shortcut, and whether something is wrong with it.
    private func words(isOn: Bool) -> Words? {
        switch hotKeys[action].status {
        case .off: nil
        case .active: isOn ? nil : Words(false, "Off in Toolbox. Until it is on again, these keys only say so.")
        case .recording(needsModifier: false): Words(false, "Press a key together with Control, Option or Command. Press Escape to cancel.")
        case .recording(needsModifier: true): Words(true, "Hold Control, Option or Command while you press the key.")
        case .failed(.usedByLilt(let owner)): Words(true, "“\(owner.title)” has these keys already.")
        case .failed(.usedByMacOS): Words(true, "macOS uses these keys itself, so they may never reach Lilt. You can free them in System Settings › Keyboard › Keyboard Shortcuts.")
        case .failed(.usedByAnotherApp): Words(true, "Another app uses these keys. Choose others, or free them there and record them again.")
        case .failed(.refused): Words(true, "macOS did not accept these keys. Record them again, or choose others.")
        }
    }
}

extension ShortcutAction {
    var color: Color {
        switch self {
        case .island: .indigo
        case .line: .mint
        case .notes: .yellow
        case .nowPlaying, .agents, .shelf, .clipboard, .vitals, .devTools, .stayAwake: part?.color ?? .gray
        }
    }
}

/// A shortcut on a button. Pressing the button records the next keys as the new shortcut.
private struct ShortcutRecorder: View {
    let purpose: String
    @Binding var shortcut: IslandShortcut?
    let hotKey: GlobalHotKey

    var body: some View {
        HStack(spacing: 8) {
            Button(hotKey.isRecording ? "Press the keys…" : shortcut?.title ?? "Record Shortcut") {
                if hotKey.isRecording { hotKey.stopRecording() } else { hotKey.record { shortcut = $0 } }
            }
            .accessibilityLabel(Text("Shortcut: \(purpose)"))
            .accessibilityValue(Text(hotKey.isRecording ? "Recording, press the keys" : shortcut?.spokenTitle ?? "None"))
            .accessibilityHint(Text("Records a new shortcut"))
            if shortcut != nil, !hotKey.isRecording {
                Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Clear")
                    .accessibilityLabel(Text("Clear the shortcut: \(purpose)"))
            }
        }
    }
}
