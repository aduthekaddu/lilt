import AppKit
import LiltCore
import LiltletKit
import SwiftUI
import UniformTypeIdentifiers

/// The Liltlets on this Mac, each with its switch. What one may do is said before it is switched on for the first time,
/// and again when its files have changed since.
struct LiltletSettings: View {
    @Bindable var preferences: Preferences
    let source: LiltletSource
    @LocalState var look: Look?
    @LocalState private var isTargeted = false
    @LocalState private var didCopy = false

    /// The sheet about one of them.
    struct Look: Identifiable {
        var folder: LiltletFolder
        /// Whether it is there to switch the Liltlet on.
        var asks: Bool
        var id: String { folder.id }
    }

    static let guide = URL(string: "https://github.com/aduthekaddu/lilt/blob/main/docs/liltlets.md")!
    private static let command = "lilt plugin new tea-time"

    var body: some View {
        Form {
            Section {
                Toggle("Show Liltlets", isOn: $preferences[.liltlets])
            } footer: {
                note("A Liltlet is a small program with a page of its own on the island. macOS keeps it away from your files and apps, and it runs while you look at its page. If one stops or hangs, only its own page says so.")
            }
            Section {
                ForEach(source.folders) { folder in
                    LiltletSetting(folder: folder, standing: source.standing(of: folder), failure: source.failures[folder.id], isOn: isOn(folder)) { look = Look(folder: folder, asks: false) }
                }
                if source.folders.isEmpty { Text("There is none yet.").foregroundStyle(.secondary) }
                if let problem = source.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Add…", action: choose)
                    Button("Open Folder", action: openFolder)
                    Spacer()
                    Text("or drop one here").font(.callout).foregroundStyle(.tertiary)
                }
            } header: {
                Text("Liltlets on this Mac").item("liltletList")
            } footer: {
                note("A new one is off until you have seen what it may do. When its files change, Lilt asks again.")
            }
            .disabled(!preferences[.liltlets])
            Section {
                HStack {
                    Text(Self.command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button(didCopy ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        didCopy = NSPasteboard.general.setString(Self.command, forType: .string)
                    }
                }
                Link("How a Liltlet is made", destination: Self.guide)
            } header: {
                Text("Make one").item("liltletCommand")
            } footer: {
                note("A Liltlet is a folder with a small description and a program in any language. The `lilt` command writes one to start from, tries it and adds it.")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard preferences[.liltlets], !urls.isEmpty else { return false }
            urls.forEach { source.add($0) }
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(6)
                .opacity(isTargeted && preferences[.liltlets] ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: isTargeted)
                .allowsHitTesting(false)
        }
        .onAppear { source.refresh() }
        .sheet(item: $look) { look in
            LiltletSheet(folder: look.folder, standing: source.standing(of: look.folder), asks: look.asks, failure: source.failures[look.folder.id]) {
                source.set(look.folder, on: true)
                self.look = nil
            } remove: {
                source.remove(look.folder)
                self.look = nil
            } close: {
                self.look = nil
            }
        }
    }

    /// Switching one on that the user has not agreed to as it is now shows first what it may do.
    private func isOn(_ folder: LiltletFolder) -> Binding<Bool> {
        Binding {
            source.standing(of: folder) == .on
        } set: { on in
            if on, source.standing(of: folder) != .off { look = Look(folder: folder, asks: true) } else { source.set(folder, on: on) }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose the folder of a Liltlet."
        if panel.runModal() == .OK { panel.urls.forEach { source.add($0) } }
    }

    private func openFolder() {
        try? FileManager.default.createDirectory(at: source.own, withIntermediateDirectories: true)
        NSWorkspace.shared.open(source.own)
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// The symbol of a Liltlet as on the island: its colour on black.
struct LiltletTile: View {
    let folder: LiltletFolder
    var isOn = true
    var size: CGFloat = 34

    var body: some View {
        let accent = LiltletInk.accent(folder.manifest?.accent, or: LiltStyle.defaultAccent)
        let symbol = folder.manifest.map(\.symbol).flatMap { KnownSymbols.has($0) ? $0 : nil } ?? LiltletManifest.defaultSymbol
        Image(systemName: symbol)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(.black)
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(RadialGradient(colors: [accent.opacity(0.34), accent.opacity(0.06)], center: .top, startRadius: 0, endRadius: size))
            }
            .saturation(isOn ? 1 : 0.15)
            .accessibilityHidden(true)
    }
}

private struct LiltletSetting: View {
    let folder: LiltletFolder
    let standing: LiltletChoice.Standing
    let failure: LiltletFailure?
    @Binding var isOn: Bool
    let showMore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            LiltletTile(folder: folder, isOn: standing == .on)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.title)
                Text(words.text).font(.system(size: 11)).foregroundStyle(words.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button(action: showMore) { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .help("What it may do")
                .accessibilityLabel(Text("About \(folder.title)"))
            if folder.manifest != nil {
                Toggle(folder.title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .animation(.easeOut(duration: 0.15), value: standing)
        .accessibilityElement(children: .contain)
    }

    private var words: (text: String, isProblem: Bool) {
        switch folder.content {
        case .broken(let problem): (problem.inFile, true)
        case .ready(let manifest, _):
            if standing == .changed { ("Its files have changed, so it is off until you look at it again.", true) }
            else if standing == .on, let failure { ("\(failure.title). \(failure.detail)", true) }
            else { (manifest.detail, false) }
        }
    }
}

private extension LiltletProblem {
    /// A place is one in the manifest. What has none says itself what is wrong.
    var inFile: String { place.isEmpty ? reason : "In \(LiltletManifest.fileName), \(reason.hasPrefix("is ") ? "\(place) \(reason)" : description)" }
}

extension LiltletFolder {
    var title: String { manifest?.name ?? url.lastPathComponent }
}

/// What one Liltlet may do and what not, in Lilt's words. What its author says about it is marked as theirs.
struct LiltletSheet: View {
    let folder: LiltletFolder
    let standing: LiltletChoice.Standing
    /// Whether it asks to switch the Liltlet on, or only tells.
    let asks: Bool
    var failure: LiltletFailure?
    let turnOn: () -> Void, remove: () -> Void, close: () -> Void

    static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                LiltletTile(folder: folder, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(asks ? "Turn on \(folder.title)?" : folder.title).font(.headline)
                    Text(from).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            switch folder.content {
            case .broken(let problem):
                warning(problem.inFile)
            case .ready(let manifest, _):
                Text(folder.origin == .lilt ? manifest.detail : "Its author says: “\(manifest.detail)”").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if standing == .changed { warning("It is not the one you turned on. Its files have changed since then.") }
                if let failure, standing == .on { warning("\(failure.title). \(failure.detail)") }
                VStack(alignment: .leading, spacing: 14) {
                    if !manifest.access.words.isEmpty { list(manifest.access.words, head: "It may", tint: .orange) }
                    list(manifest.access.limits, head: "It cannot", tint: .green)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5)))
            }
            HStack {
                if !asks {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                    if folder.origin == .user { Button("Remove", role: .destructive, action: remove).help("Moves it, and the files it kept, to the Trash") }
                }
                Spacer()
                if asks {
                    Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                    // One that could send files away is not switched on by a Return in passing.
                    if isRisky { Button("Turn On", action: turnOn) } else { Button("Turn On", action: turnOn).keyboardShortcut(.defaultAction) }
                } else {
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }

    private var isRisky: Bool { folder.manifest.map { $0.access.internet && !$0.access.folders.isEmpty } ?? false }

    private var from: String {
        let origin = folder.origin == .lilt ? "Comes with Lilt" : folder.manifest?.author.map { "By \($0), from your Liltlets folder" } ?? "From your Liltlets folder"
        return [origin, folder.origin == .user ? folder.manifest?.version.map { "version \($0)" } : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func list(_ lines: [(symbol: String, text: String)], head: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(head).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(lines, id: \.text) { line in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: line.symbol).symbolRenderingMode(.hierarchical).foregroundStyle(tint).frame(width: 18)
                    Text(line.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
