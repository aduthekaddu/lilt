import Foundation
import LiltletKit

/// What was measured in the last minute, and the card it makes.
struct Connection {
    /// One measurement a second, for a minute.
    static let most = 60
    /// Slower than this counts as no answer.
    static let patience = 0.9

    /// The delay of each server, in seconds, as often as it was asked. Nil where none answered.
    private(set) var rounds: [[Double?]] = []
    var isPaused = false

    mutating func add(_ round: [Double?]) { rounds = (rounds + [round]).suffix(Self.most) }

    /// The quickest answer of each round: what the connection can do. One server that is slow says nothing about it.
    private var delays: [Double?] { rounds.map { $0.compactMap { $0 }.min() } }

    private static func median(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.sorted()[values.count / 2] }

    /// Of the last few rounds, so the figure is steady enough to read.
    var delay: Double? { Self.median(delays.suffix(5).compactMap { $0 }) }

    /// How much the delay changes from one second to the next, which is what breaks up a call.
    var jitter: Double {
        let known = delays.compactMap { $0 }, steps = zip(known, known.dropFirst()).map { abs($0 - $1) }
        return steps.isEmpty ? 0 : steps.reduce(0, +) / Double(steps.count)
    }

    /// The share of the questions that were answered.
    var answered: Double {
        let all = rounds.flatMap { $0 }
        return all.isEmpty ? 1 : Double(all.filter { $0 != nil }.count) / Double(all.count)
    }

    enum Quality { case waiting, offline, good, fair, slow }

    var quality: Quality {
        guard !rounds.isEmpty else { return .waiting }
        // One missed answer happens. Three in a row do not on a connection that works.
        if delays.suffix(3).allSatisfy({ $0 == nil }) { return .offline }
        guard let delay else { return .offline }
        if delay < 0.06, jitter < 0.015, answered > 0.95 { return .good }
        return delay < 0.16 && jitter < 0.05 && answered > 0.9 ? .fair : .slow
    }

    private static func words(_ delay: Double?) -> String {
        guard let delay else { return "–" }
        let milliseconds = delay * 1000
        return "\(milliseconds < 10 ? milliseconds.formatted(.number.precision(.fractionLength(1))) : "\(Int(milliseconds.rounded()))") ms"
    }

    var card: LiltletCard {
        let quality = quality, known = delays.compactMap { $0 }
        let (title, subtitle, symbol, accent): (String, String, String, String) = switch quality {
        case .waiting: ("Measuring…", "Asking three servers nearby", "wifi", "#5BE0A5")
        case .offline: ("No connection", "None of the three servers answers", "wifi.slash", "#FF6B6B")
        case .good: ("Good connection", "Quick and steady, also for a call", "wifi", "#5BE0A5")
        case .fair: ("Fair connection", jitter >= 0.015 ? "Quick, but it goes up and down" : answered <= 0.95 ? "Some answers get lost" : "Fine for most things", "wifi", "#FFD75E")
        case .slow: ("Poor connection", answered <= 0.9 ? "Many answers get lost" : jitter >= 0.05 ? "Too unsteady for a call" : "Every answer takes its time", "wifi.exclamationmark", "#FF9F5A")
        }
        // A gap in the line is drawn as the top, which it is as good as.
        let top = max(0.05, (known.max() ?? 0) * 1.15), line = delays.map { $0 ?? top }
        let share = "\(Int((answered * 100).rounded(.down)))%", lowest = Self.words(known.min()), highest = Self.words(known.max())
        let range = lowest == highest ? lowest : "\(lowest) to \(highest)"
        var body: [LiltletBlock] = [
            .chart(LiltletChart(values: line.count > 1 ? line : [0, 0], low: 0, high: top, label: "Delay in the last minute",
                                text: known.isEmpty ? nil : range, moves: true)),
            LiltletBlock.rows(Server.all.enumerated().map { place, server in
                let own = rounds.suffix(3).compactMap { $0[place] }
                return LiltletRow(title: server.name, value: rounds.isEmpty ? "…" : Self.words(Self.median(own)), symbol: own.isEmpty && !rounds.isEmpty ? "xmark.circle.fill" : "checkmark.circle.fill",
                                  accent: own.isEmpty && !rounds.isEmpty ? "#FF6B6B" : "#5BE0A5")
            }).half(),
            LiltletBlock.rows([LiltletRow(title: "Varies by", value: known.count > 1 ? Self.words(jitter) : "–", symbol: "waveform.path"),
                               LiltletRow(title: "Answered", value: rounds.isEmpty ? "–" : share, symbol: "arrow.left.arrow.right"),
                               LiltletRow(title: "Measured", value: isPaused ? "Paused" : rounds.count == 1 ? "Once" : "\(rounds.count) times", symbol: "timer")]).half(),
        ]
        let report = "\(title): \(Self.words(delay)), varies by \(Self.words(jitter)), \(share) answered"
        body.append(.buttons([isPaused ? LiltletButton("Go On", id: "go", symbol: "play.fill") : LiltletButton("Pause", id: "pause", symbol: "pause.fill"),
                              LiltletButton("Copy Report", symbol: "doc.on.doc", target: .copy(report))]))
        return LiltletCard(title: title, subtitle: subtitle, value: quality == .waiting || quality == .offline ? nil : Self.words(delay), symbol: symbol, accent: accent, body: body)
    }
}
