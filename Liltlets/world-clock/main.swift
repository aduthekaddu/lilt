import Foundation
import LiltletKit

// The cities are in a file of this Liltlet's own folder. The card changes with each minute while its page is open.

let surroundings = Liltlet.surroundings
let file = surroundings.folder.appendingPathComponent("cities.json")
var clock = WorldClock(cities: (try? JSONDecoder().decode([City].self, from: Data(contentsOf: file))) ?? WorldClock.firstCities(for: .current),
                       now: Date(), home: .current, locale: surroundings.locale, uses24Hours: surroundings.uses24Hours)
var minute: DispatchWorkItem?

@MainActor func show() {
    clock.now = Date()
    Liltlet.show(clock.card)
    minute?.cancel()
    let next = DispatchWorkItem { MainActor.assumeIsolated { show() } }
    minute = next
    DispatchQueue.main.asyncAfter(deadline: .now() + 60 - clock.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60) + 0.02, execute: next)
}

@MainActor func keep() { try? JSONEncoder().encode(clock.cities).write(to: file, options: .atomic) }

Liltlet.run { event in
    switch event {
    case .open:
        clock.shift = 0
        show()
    case .press(let id):
        clock.now = Date()
        clock.press(id)
        keep()
        show()
    case .submit(_, let words):
        if let problem = clock.add(words) { return Liltlet.refuse(problem) }
        keep()
        show()
    case .close: minute?.cancel()
    }
}
