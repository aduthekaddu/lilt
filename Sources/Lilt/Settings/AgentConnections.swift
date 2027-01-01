import AppKit
import LiltCore
import SwiftUI

/// The agents' settings files as the AI Agents page shows them. Nothing is changed before the user has seen the change,
/// but for the one press that undoes what Lilt did last.
@MainActor @Observable
final class AgentConnections {
    /// A change the user looks at.
    struct Review: Identifiable {
        let id = UUID()
        let change: AgentSettingsChange
        /// Putting a copy back also undoes what someone else wrote since.
        var undoesMore = false
        /// It changed while the user looked at it, so this is a new one.
        var isNew = false
    }

    /// Undo belongs to the change named in the notice, even if a terminal changes the same file later.
    struct Undo: Equatable {
        let target: AgentHookTarget
        let copy: AgentSettingsCopy
    }

    enum Notice: Equatable {
        case done(String, undo: Undo?)
        case problem(String)
    }

    private(set) var status: [AgentHookTarget: AgentHookInstaller.Status] = [:]
    private(set) var copies: [AgentHookTarget: [AgentSettingsCopy]] = [:]
    private(set) var readsLimits = false
    private(set) var notice: Notice?
    var review: Review?

    let home: URL
    let cliPath: String

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, cliPath: String = AgentHookInstaller.cliPath(bundle: Bundle.main.bundleURL)) {
        self.home = home
        self.cliPath = cliPath
    }

    /// The agents that are on this Mac, or that Lilt is still connected to.
    var present: [AgentHookTarget] { AgentHookTarget.allCases.filter { $0.isPresent(home: home) || (status[$0] ?? .absent) != .absent } }

    func refresh() {
        status = Dictionary(uniqueKeysWithValues: AgentHookTarget.allCases.map { ($0, AgentHookInstaller.status($0, cliPath: cliPath, home: home)) })
        copies = Dictionary(uniqueKeysWithValues: AgentHookTarget.allCases.map { ($0, AgentHookInstaller.copies($0, home: home)) })
        readsLimits = AgentHookInstaller.readsLimits(home: home)
    }

    func connect(_ target: AgentHookTarget) { look(at: target, .connect(cliPath: cliPath)) }
    func disconnect(_ target: AgentHookTarget) { look(at: target, .disconnect) }
    func setReadsLimits(_ reads: Bool) { look(at: .claude, .readLimits(reads, cliPath: cliPath)) }

    /// Shows what a copy would change. The newest one goes back at once when nobody else has changed the file since: then
    /// nothing is lost, and what Lilt wrote is kept as a copy too.
    func putBack(_ copy: AgentSettingsCopy, of target: AgentHookTarget) {
        attempt {
            let change = try AgentHookInstaller.change(target, .restore(copy), home: home)
            guard AgentHookInstaller.isUntouched(change, home: home) else { return show(change, undoesMore: true) }
            do { try carryOut(change) } catch AgentHookInstaller.InstallError.changedMeanwhile {
                // Someone saved the file in this very moment.
                look(at: target, .restore(copy), undoesMore: true)
            }
        }
    }

    func undo(_ target: AgentHookTarget) {
        guard case .done(_, let undo?) = notice, undo.target == target else { return }
        putBack(undo.copy, of: target)
    }

    /// Does exactly what the user saw. If the file has changed since, it shows the change again and does nothing.
    func confirm() {
        guard let review else { return }
        do {
            try carryOut(review.change)
            self.review = nil
        } catch AgentHookInstaller.InstallError.changedMeanwhile {
            self.review = nil
            look(at: review.change.target, review.change.edit, undoesMore: review.undoesMore || review.change.edit.isRestore, isNew: true)
        } catch {
            self.review = nil
            notice = .problem(error.localizedDescription)
            refresh()
        }
    }

    private func look(at target: AgentHookTarget, _ edit: AgentSettingsEdit, undoesMore: Bool = false, isNew: Bool = false) {
        attempt { show(try AgentHookInstaller.change(target, edit, home: home), undoesMore: undoesMore, isNew: isNew) }
    }

    private func show(_ change: AgentSettingsChange, undoesMore: Bool, isNew: Bool = false) {
        if change.changesSomething || undoesMore {
            review = Review(change: change, undoesMore: undoesMore, isNew: isNew)
            notice = nil
        } else {
            notice = .done("Nothing to change in \(change.path).", undo: nil)
        }
    }

    private func carryOut(_ change: AgentSettingsChange) throws {
        let undo = try AgentHookInstaller.apply(change, home: home).map { Undo(target: change.target, copy: $0) }
        let name = change.target.title
        notice = switch change.edit {
        case .connect: .done("\(name) is connected.", undo: undo)
        case .disconnect: .done("\(name) is disconnected.", undo: undo)
        case .readLimits(let reads, _): .done(reads ? "Claude's status line tells Lilt the limits." : "Lilt is out of Claude's status line.", undo: undo)
        case .restore: .done("\(name)'s settings are as they were.", undo: nil)
        }
        refresh()
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { notice = .problem(error.localizedDescription) }
        refresh()
    }
}

/// What will change in the file, before it does.
struct AgentChangeSheet: View {
    let review: AgentConnections.Review
    let confirm: () -> Void, cancel: () -> Void

    static let width: CGFloat = 540
    private var change: AgentSettingsChange { review.change }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                PipView(mood: .calm, tint: change.target.agent.tint, size: 32)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.black))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.title).font(.headline)
                    Text(change.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Text(change.summary).fixedSize(horizontal: false, vertical: true)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if change.changesSomething {
                AgentChangeLines(change: change)
                Label("Lilt keeps a copy of the file first. You can put it back on this page.", systemImage: "clock.arrow.circlepath")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(change.changesSomething ? "Cancel" : "Close", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                // Return does not undo what someone else wrote.
                if change.changesSomething {
                    if review.undoesMore { Button(change.verb, role: .destructive, action: confirm) } else { Button(change.verb, action: confirm).keyboardShortcut(.defaultAction) }
                }
            }
        }
        .padding(20)
        .frame(width: Self.width)
    }

    private var warning: String? {
        if !change.changesSomething { return "The settings changed again and already match this copy. Nothing needs to change." }
        if review.undoesMore { return "The file or its location has changed since this copy. Putting it back can undo later changes too." }
        return review.isNew ? "The file changed while you were looking. This is how it would change now." : nil
    }
}

/// The lines that come and go, as in a code review.
private struct AgentChangeLines: View {
    let change: AgentSettingsChange

    var body: some View {
        let preview = change.preview, rows = preview.rows, counts = preview.counts
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("What changes").font(.system(size: 11, weight: .semibold))
                if !rows.isEmpty, let note = preview.note {
                    Text(note).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                if counts.added > 0 { Text("+\(counts.added)").foregroundStyle(.green) }
                if counts.removed > 0 { Text("−\(counts.removed)").foregroundStyle(.red) }
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
            .padding(.horizontal, 10).frame(height: 26)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(counts.added) lines added, \(counts.removed) removed"))
            Divider()
            if rows.isEmpty, let note = preview.note {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(10)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in line(row) }
                    }
                    .padding(.vertical, 6)
                }
                .frame(height: min(260, max(60, CGFloat(rows.count) * 34)))
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator) }
    }

    @ViewBuilder private func line(_ row: AgentSettingsChange.Row) -> some View {
        switch row {
        case .changed(let line):
            let isNew = line.kind == .added
            code(line.text, sign: isNew ? "+" : "−", tint: isNew ? .green : .red)
                .accessibilityLabel(Text("\(isNew ? "Added" : "Removed"): \(line.text.trimmingCharacters(in: .whitespaces))"))
        case .around(let text):
            code(text, sign: " ", tint: nil)
        case .same(let count):
            Text(count == 1 ? "1 line stays as it is" : "\(count) lines stay as they are")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                .padding(.leading, 28).padding(.vertical, 3)
        }
    }

    /// A long line goes on below its own start, so it cannot be taken for two.
    private func code(_ text: String, sign: String, tint: Color?) -> some View {
        let start = text.prefix { $0 == " " }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(sign).foregroundStyle(tint ?? .secondary).frame(width: 10).accessibilityHidden(true)
            Text(text.dropFirst(start.count)).foregroundStyle(tint == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CGFloat(min(start.count, 24)) * 6.2)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .textSelection(.enabled)
        .padding(.horizontal, 10).padding(.vertical, 1.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint?.opacity(0.12) ?? .clear)
    }
}
