import Foundation
import LiltletKit

// Three connections a second while its page is open and it is not paused, and nothing otherwise.

var connection = Connection()
var isOpen = false
var work: Task<Void, Never>?

@MainActor func measure() {
    work?.cancel()
    guard isOpen, !connection.isPaused else { return }
    work = Task { @MainActor in
        while !Task.isCancelled {
            async let pause: Void? = try? Task.sleep(for: .seconds(1))
            let round = await withTaskGroup(of: (Int, Double?).self) { group in
                for (place, server) in Server.all.enumerated() {
                    group.addTask { (place, await answer(of: server)) }
                }
                var round = [Double?](repeating: nil, count: Server.all.count)
                for await (place, delay) in group { round[place] = delay }
                return round
            }
            guard !Task.isCancelled else { return }
            connection.add(round)
            Liltlet.show(connection.card)
            _ = await pause
        }
    }
}

/// On a thread of its own, as it waits.
func answer(of server: Server) async -> Double? {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: server.delay(within: Connection.patience)) }
    }
}

Liltlet.run { event in
    switch event {
    case .open: isOpen = true
    case .close: isOpen = false
    case .press("pause"): connection.isPaused = true
    case .press("go"): connection.isPaused = false
    case .press, .submit: break
    }
    if isOpen { Liltlet.show(connection.card) }
    measure()
}
