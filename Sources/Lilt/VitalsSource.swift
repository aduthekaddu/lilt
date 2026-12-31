import Foundation
import LiltCore
import Observation

/// The figures of the open vitals page. It looks at the Mac once a second while the page shows, and not at
/// all otherwise.
@MainActor
@Observable
final class VitalsMonitor {
    private(set) var ledger = VitalsLedger()
    /// What the apps are ranked by. It stays as it was chosen until Lilt quits.
    var ranking: VitalsMeter = .cpu
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private let look: @Sendable () async -> VitalsSample
    @ObservationIgnored private let first: Duration
    @ObservationIgnored private let interval: Duration

    var isWatching: Bool { watch != nil }

    /// Figures need two looks. The second comes after `first`, so the page fills as soon as it is open.
    init(first: Duration = .milliseconds(300), interval: Duration = .seconds(1), look: @escaping @Sendable () async -> VitalsSample) {
        self.first = first
        self.interval = interval
        self.look = look
    }

    convenience init() {
        let probe = VitalsProbe()
        self.init { await probe.look() }
    }

    func setWatching(_ on: Bool) {
        guard on != isWatching else { return }
        watch?.cancel()
        watch = nil
        guard on else { return }
        // What happened while nobody looked is not known.
        ledger = VitalsLedger()
        watch = Task { [weak self, look, first, interval] in
            var next = ContinuousClock.now, wait = first
            while !Task.isCancelled {
                let sample = await look()
                guard !Task.isCancelled, self?.ledger.take(sample) != nil else { return }
                next = max(next.advanced(by: wait), .now)
                wait = interval
                try? await Task.sleep(until: next, tolerance: interval / 50)
            }
        }
    }
}

/// Keeps the vitals page among the island's pages. It never shows in the closed island.
@MainActor
final class VitalsSource: ActivitySource {
    private var host: ActivityHost?

    func start(_ host: ActivityHost) {
        self.host = host
        // The oldest of all, so it is the last page before Home.
        host.upsert(Activity(id: IslandModel.vitalsID, source: "vitals", priority: .background, content: .vitals, startedAt: .distantPast))
    }

    func stop() {
        host?.end(IslandModel.vitalsID)
        host = nil
    }
}

/// Peeks when the Mac gets so hot that macOS slows it down. macOS tells when that changes, so it costs nothing
/// until then.
@MainActor
final class HeatSource: ActivitySource {
    static let activityID: ActivityID = "heat"
    private var host: ActivityHost?
    private var watch = HeatWatch()
    private var observer: NSObjectProtocol?
    private let heat: () -> Heat
    private let stays: TimeInterval

    init(stays: TimeInterval, heat: @escaping () -> Heat = { Heat(ProcessInfo.processInfo.thermalState) }) {
        self.stays = stays
        self.heat = heat
    }

    func start(_ host: ActivityHost) {
        self.host = host
        watch = HeatWatch()
        observer = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        look()
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        host?.end(Self.activityID)
        host = nil
    }

    func look() {
        let heat = heat(), now = Date()
        guard watch.changed(to: heat) else { return }
        let content = heat == .critical
            ? GenericContent(title: "Your Mac is too hot", subtitle: "Let it cool down", symbol: "thermometer.sun.fill", accent: ActivityColor(red: 1, green: 0.29, blue: 0.26))
            : GenericContent(title: "Your Mac is hot", subtitle: "macOS slows it down", symbol: "thermometer.high", accent: ActivityColor(red: 1, green: 0.62, blue: 0.04))
        // It leaves just before its peek would end, so nothing lingers in the wings.
        host?.upsert(Activity(id: Self.activityID, source: "heat", priority: .urgent, content: .generic(content), startedAt: now,
                              expiresAt: now.addingTimeInterval(max(1, stays - 0.05))), alert: true)
    }
}
