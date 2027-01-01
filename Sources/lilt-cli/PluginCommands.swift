import Darwin
import Foundation
import LiltCore
import LiltletKit

/// `lilt plugin`: making, trying and adding a Liltlet.
enum PluginCommands {
    static func run(_ arguments: [String], options: [String: String], target: Int32?) -> Never {
        let names = Array(arguments.dropFirst())
        do {
            switch arguments.first {
            case "new": try make(named(names, "the name of the new one, such as tea-time"), options)
            case "check": try check(folder(names), options)
            case "add": try add(folder(names), options, target)
            case "list": list(options)
            case "remove": try remove(named(names, "the name that lilt plugin list shows"), options, target)
            default: fail("plugin expects new, check, add, list or remove")
            }
        } catch { fail("\((error as? LiltletProblem).map(\.description) ?? error.localizedDescription)", status: 1) }
        exit(0)
    }

    private static func named(_ names: [String], _ what: String) -> String {
        guard names.count == 1, let name = names.first else { fail("this needs \(what)") }
        return name
    }

    /// The folder that is named, or the one that the command runs in.
    private static func folder(_ names: [String]) -> URL {
        guard names.count < 2 else { fail("this takes one folder") }
        return URL(fileURLWithPath: names.first ?? ".", isDirectory: true).standardizedFileURL
    }

    private static func places(_ options: [String: String]) -> (programs: URL, files: URL) {
        options["support"].map { LiltletFolder.home(in: URL(fileURLWithPath: $0, isDirectory: true)) } ?? LiltletFolder.home()
    }

    private static func make(_ name: String, _ options: [String: String]) throws {
        let language = options["language"] ?? PluginCommand.Language.sh.rawValue
        guard let known = PluginCommand.Language(rawValue: language) else {
            fail("--language is \(PluginCommand.Language.allCases.map(\.rawValue).joined(separator: " or ")); a Liltlet can be written in any other too")
        }
        let starter = try PluginCommand.Starter(name, language: known), files = FileManager.default
        let folder = URL(fileURLWithPath: starter.manifest.id, isDirectory: true)
        guard !files.fileExists(atPath: folder.path) else { fail("there is already a \(starter.manifest.id) here", status: 1) }
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        for (file, text) in starter.files { try Data(text.utf8).write(to: folder.appendingPathComponent(file)) }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent(starter.manifest.run[0]).path)
        print("""
            Made \(starter.manifest.id)/. Now change \(starter.manifest.id)/\(starter.manifest.run[0]) and \(starter.manifest.id)/\(LiltletManifest.fileName), then
              lilt plugin check \(starter.manifest.id)     shows its card here
              lilt plugin add \(starter.manifest.id)       puts it in Lilt
            """)
    }

    /// Starts it as Lilt would, behind the same fence, and prints its first card. Its files go to a folder that is removed again.
    private static func check(_ folder: URL, _ options: [String: String]) throws {
        _ = try LiltletFolder.files(in: folder)
        guard let text = try? Data(contentsOf: folder.appendingPathComponent(LiltletManifest.fileName)) else { throw LiltletProblem("", "there is no \(LiltletManifest.fileName) in \(folder.lastPathComponent)") }
        let manifest: LiltletManifest, unknown: [String]
        do { (manifest, unknown) = try LiltletManifest.readAll(text) } catch { throw LiltletProblem("", "\(LiltletManifest.fileName): \(error)") }
        for name in unknown { warn("\(LiltletManifest.fileName): Lilt does not know \(name)") }
        // Nobody has agreed to this yet, and it is the one thing that can do harm.
        if manifest.access.internet, !manifest.access.folders.isEmpty, options["allow"] == nil {
            throw LiltletProblem("", "\(manifest.name) wants to read \(manifest.access.folders.formatted(.list(type: .and))) and to use the internet, so it could send away what is there. If you trust it, add --allow.")
        }
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-plugin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }

        let seen = Seen()
        let fence = try LiltletFence(manifest, code: folder, data: data)
        let hours = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        let environment = fence.environment(locale: Locale.current.identifier, timeZone: TimeZone.current.identifier, uses24Hours: !hours.contains("a"))
        let started = Date()
        let process = try LiltletProcess(fence, environment: environment, first: .open, namesUnknown: true) { seen.hear($0) }
        _ = wait(atMost: LiltletLedger.startsWithin) { seen.card != nil || seen.failure != nil ? true : nil }
        let taken = Date().timeIntervalSince(started)
        if !seen.hasEnded {
            process.tell(.close)
            process.stop()
            _ = wait(atMost: 4) { seen.hasEnded ? true : nil }
        }
        guard let card = seen.card else {
            let problem = seen.failure ?? .silent
            throw LiltletProblem("", "\(manifest.name): \(problem.title). \(problem.detail)")
        }
        print(PluginCommand.text(card))
        print("\n\(manifest.name) works. Its first card took \(taken.formatted(.number.precision(.fractionLength(2)))) s, and is \(Int(LiltletLayout.height(of: card))) of \(Int(LiltletLayout.tallest)) points tall.")
        for word in manifest.access.words { print("It may: \(word.text)") }
    }

    /// What the program did up to its first card. Told on the main queue alone.
    private final class Seen: @unchecked Sendable {
        private(set) var card: LiltletCard?
        private(set) var failure: LiltletFailure?
        private(set) var hasEnded = false

        func hear(_ report: LiltletProcess.Report) {
            switch report {
            case .said(.card(let new)): card = card ?? new
            case .said(.refuse): break
            case .passedOver(let names): if card == nil { for name in names { warn("Lilt does not know \(name)") } }
            case .broke(let problem): failure = failure ?? problem
            case .ended(let end, let words):
                hasEnded = true
                if card == nil, failure == nil { failure = end == .exited(0) ? .showedNothing : .crashed(end, lastWords: words) }
            }
        }
    }

    private static func add(_ folder: URL, _ options: [String: String], _ target: Int32?) throws {
        let added = try LiltletFolder.add(folder, to: places(options).programs)
        if case .broken(let problem) = added.content { throw problem }
        print("\(added.manifest?.name ?? added.id) is in Lilt, and off. \(tellLilt(options, target) ? "Its switch is on the page that Lilt's Settings show now." : "Turn it on in Lilt's Settings, under Liltlets.")")
    }

    private static func list(_ options: [String: String]) {
        let own = LiltProcesses.executablePath(ProcessInfo.processInfo.processIdentifier).map { URL(fileURLWithPath: $0) }
        let bundled = own?.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Liltlets", isDirectory: true)
        for folder in LiltletFolder.all(bundled: bundled, own: places(options).programs) {
            switch folder.content {
            case .ready(let manifest, _): print("\(manifest.id)\t\(manifest.name)\t\(folder.origin == .lilt ? "comes with Lilt" : folder.url.path)")
            case .broken(let problem): print("\(folder.url.lastPathComponent)\t\(problem)\t\(folder.url.path)")
            }
        }
    }

    private static func remove(_ name: String, _ options: [String: String], _ target: Int32?) throws {
        let places = places(options)
        guard let folder = LiltletFolder.all(bundled: nil, own: places.programs).first(where: { $0.manifest?.id == name || $0.url.lastPathComponent == name }) else {
            throw LiltletProblem("", "there is no \(name) in \(places.programs.path)")
        }
        try FileManager.default.trashItem(at: folder.url, resultingItemURL: nil)
        if let id = folder.manifest?.id { try? FileManager.default.trashItem(at: places.files.appendingPathComponent(id), resultingItemURL: nil) }
        _ = tellLilt(options, target)
        print("\(folder.manifest?.name ?? name) is in the Trash.")
    }

    /// Has a running Lilt look at its folder again. False when there is none.
    private static func tellLilt(_ options: [String: String], _ target: Int32?) -> Bool {
        guard options["support"] == nil else { return false }
        let audience = LiltAudience.resolve(target: target, lookup: LiltProcesses.lookup(matching: target))
        guard audience.refusal == nil else { return false }
        return send(LiltCommand.Delivery(name: LiltCommand.notificationName, object: "liltlets"), to: audience.listeners) == .accepted()
    }
}
