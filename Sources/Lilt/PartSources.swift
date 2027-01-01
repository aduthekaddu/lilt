import LiltCore

/// Starts what runs for a part when it is turned on, and stops all of it when it is turned off. Nothing of a part
/// that is off runs: no observer, no timer, no helper process, no socket.
@MainActor
final class PartSources {
    /// What runs for a part. Asked for each time the part starts.
    private let sources: (LiltPart) -> [ActivitySource]
    private var running: [LiltPart: [ActivitySource]] = [:]

    init(_ sources: @escaping (LiltPart) -> [ActivitySource]) {
        self.sources = sources
    }

    /// Safe to repeat.
    func follow(_ toolbox: Toolbox, host: ActivityHost) {
        for part in LiltPart.allCases where toolbox.isOn(part) != (running[part] != nil) {
            if let stopped = running.removeValue(forKey: part) {
                stopped.forEach { $0.stop() }
            } else {
                let started = sources(part)
                running[part] = started
                started.forEach { $0.start(host) }
            }
        }
    }
}
