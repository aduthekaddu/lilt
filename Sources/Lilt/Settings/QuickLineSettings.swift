import LiltCore
import SwiftUI

/// The quick line's shortcut, and the snippets and commands it knows by name.
struct QuickLineSettings: View {
    @Bindable var preferences: Preferences
    let hotKey: GlobalHotKey
    let source: QuickLineSource

    var body: some View {
        let book = source.line.book
        Form {
            if let error = source.line.bookError {
                Section {
                    Label(error.rawValue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    switch error {
                    case .unsaved: Button("Try Again") { source.change { _ in } }
                    case .tooLarge: Button("OK") { source.line.bookError = nil }
                    }
                }
            }
            Section {
                LabeledContent("Open the quick line") {
                    ShortcutRecorder(shortcut: $preferences.lineShortcut, hotKey: hotKey, purpose: "open the quick line")
                }
                if case .failed(let problem) = hotKey.status {
                    Label(problem == .refused ? "Not available" : preferences.lineShortcut == preferences.shortcut
                          ? "Opens and closes the island already" : "Used by another app", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Keyboard shortcut")
            } footer: {
                Text(hotKey.isRecording ? "Press a key together with Control, Option or Command. Press Escape to cancel."
                     : "Works in every app. On the open island, Command-K opens the line too.").foregroundStyle(.secondary)
            }
            Section {
                ForEach(Array(book.snippets.enumerated()), id: \.offset) { index, snippet in
                    LineBookRow(name: snippet.name, text: snippet.text, isTaken: book.snippets[..<index].contains { $0.id == snippet.id }, isCode: false,
                                prompt: "Text to copy") { name, text in
                        source.change { if $0.snippets.indices.contains(index) { $0.snippets[index] = LineSnippet(name: name, text: text) } }
                    } remove: {
                        source.change { if $0.snippets.indices.contains(index) { $0.snippets.remove(at: index) } }
                    }
                }
                Button("Add Snippet") { source.change { $0.snippets.append(LineSnippet(name: "", text: "")) } }
                    .disabled(book.snippets.last?.name.isEmpty == true)
            } header: {
                Text("Snippets")
            } footer: {
                Text("Type a snippet's name and press Return to copy its text. On the line, “snippet sig: Best, Ada” saves one.").foregroundStyle(.secondary)
            }
            Section {
                ForEach(Array(book.commands.enumerated()), id: \.offset) { index, command in
                    LineBookRow(name: command.name, text: command.script, isTaken: book.commands[..<index].contains { $0.id == command.id }, isCode: true,
                                prompt: "Shell command", shows: command.showsOutput) { name, script in
                        source.change {
                            guard $0.commands.indices.contains(index) else { return }
                            $0.commands[index].name = name
                            $0.commands[index].script = LineCommand.plain(script)
                        }
                    } show: { shows in
                        source.change { if $0.commands.indices.contains(index) { $0.commands[index].showsOutput = shows } }
                    } remove: {
                        source.change { if $0.commands.indices.contains(index) { $0.commands.remove(at: index) } }
                    }
                }
                Button("Add Command") { source.change { $0.commands.append(LineCommand(name: "", script: "")) } }
                    .disabled(book.commands.last?.name.isEmpty == true)
            } header: {
                Text("Commands")
            } footer: {
                Text("A command runs in your login shell each time you type its name and press Return, and never from pasted text. Words after the name go to it as its arguments. What it writes can be copied from the island when it is done.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                LabeledContent(book.tape.count == 1 ? "1 answer" : "\(book.tape.count) answers") {
                    Button("Clear") { source.change { $0.clearTape() } }.disabled(book.tape.isEmpty)
                }
            } header: {
                Text("Recent answers")
            } footer: {
                Text("The last \(LineBook.maximumTape) answers stay on this Mac. Press the up arrow on an empty line to go back through them.").foregroundStyle(.secondary)
            }
        }
        .onDisappear {
            // One that was never filled in is no snippet.
            source.change { book in
                book.snippets.removeAll { $0.name.isEmpty && $0.text.isEmpty }
                book.commands.removeAll { $0.name.isEmpty && $0.script.isEmpty }
            }
        }
    }
}

/// A name, and what it stands for.
private struct LineBookRow: View {
    let name: String
    let text: String
    let isTaken: Bool
    let isCode: Bool
    let prompt: String
    var shows = false
    let change: (String, String) -> Void
    /// Only a command has something to show.
    var show: ((Bool) -> Void)?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("Name", text: Binding(get: { name }, set: { change(String($0.prefix(LineBook.maximumNameLength)), text) }), prompt: Text("Name"))
                    .labelsHidden()
                    .frame(width: 120)
                TextField(prompt, text: Binding(get: { text }, set: { change(name, $0) }), prompt: Text(prompt), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(1...4)
                    .font(isCode ? .system(.body, design: .monospaced) : .body)
                Button(action: remove) { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Remove")
                    .accessibilityLabel(Text("Remove \(name)"))
            }
            if let show {
                Toggle("Show the last line it writes on the closed island", isOn: Binding(get: { shows }, set: { show($0) }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .padding(.leading, 128)
            }
            if isTaken { Text("The one above has this name already").font(.caption).foregroundStyle(.orange) }
        }
        .textFieldStyle(.roundedBorder)
    }
}
