import Foundation
import LiltCore
import LiltletKit
@testable import Lilt

extension LiltletPage {
    /// A card with one of every kind of block.
    static let tea = LiltletPage(manifest: LiltletManifest(id: "tea", name: "Tea Time", detail: "Counts your cups", author: "Ada", run: ["tea"]), card: LiltletCard(
        title: "Three cups today", subtitle: "The last one at half past two", value: "3", symbol: "cup.and.saucer.fill", accent: "#FFB36B",
        body: [
            .chart(LiltletChart(values: [1, 2.5, 2, 4, 3.5, 3, 3], low: 0, label: "This week", text: "19 in all", marks: ["Mon", "Wed", "Fri", "Sun"], marker: 0.5)).half(),
            .rows([
                LiltletRow(title: "Green tea", detail: "morning", value: "1", symbol: "leaf.fill", accent: "#8CD790", isOn: true, target: .press("green")),
                LiltletRow(title: "Earl Grey", value: "2", symbol: "cup.and.saucer.fill", isOn: false, target: .press("grey"), action: LiltletButton("Remove", id: "x", symbol: "xmark")),
                LiltletRow(title: "A tea with a very long name that goes on", detail: "evening", value: "0"),
            ]).half(),
            .gauges([LiltletGauge(label: "Caffeine", value: 0.72, text: "180 mg", warns: true), LiltletGauge(label: "Water", value: 0.4), LiltletGauge(label: "Goal", value: 1)]),
            .input(LiltletInput(id: "name", placeholder: "Add another tea")),
            .buttons([LiltletButton("Add a cup", id: "add", symbol: "plus", style: .prominent), LiltletButton("Copy", symbol: "doc.on.doc", target: .copy("3 cups")), LiltletButton("Start over", id: "over", style: .destructive)]),
            .text(["Drink some water too."]),
        ]), status: .ready, cards: 1)

    static let failed = tea.with { $0.status = .failed(.crashed(.exited(1), lastWords: "ZeroDivisionError: division by zero")) }

    func with(_ change: (inout LiltletPage) -> Void) -> LiltletPage {
        var page = self
        change(&page)
        return page
    }
}

/// A folder for Liltlets that are written for a test, in place of the user's.
final class LiltletHouse {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("lilt-liltlets-\(UUID().uuidString)", isDirectory: true)
    var own: URL { LiltletFolder.home(in: support).programs }

    /// Writes one whose program is this shell script, and returns its folder.
    @discardableResult
    func add(_ id: String, name: String? = nil, detail: String = "For a test", access: [String: Any] = [:], script: String) throws -> URL {
        let folder = own.appendingPathComponent(id, isDirectory: true), program = folder.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["lilt": 1, "id": id, "name": name ?? id, "description": detail, "run": "run", "access": access]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent(LiltletManifest.fileName))
        try Data(("#!/bin/sh\n" + script).utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return folder
    }

    deinit { try? FileManager.default.removeItem(at: support) }
}

extension LiltletSource {
    /// One that looks at no folder of the user's.
    static func quiet(_ house: LiltletHouse = LiltletHouse(), choices: [String: LiltletChoice] = [:]) -> LiltletSource {
        LiltletSource(choices: choices, bundled: nil, support: house.support)
    }
}
