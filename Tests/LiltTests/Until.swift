import Foundation

/// Waits until `condition` holds, and returns whether it did. It gives up after a number of looks,
/// not at a time: the suites share the main thread, and another test can hold it past any deadline
/// before this one has looked once.
@MainActor
@discardableResult
func until(looks: Int = 250, every pause: Duration = .milliseconds(20), _ condition: () throws -> Bool) async rethrows -> Bool {
    for _ in 0..<looks {
        if try condition() { return true }
        try? await Task.sleep(for: pause)
    }
    return try condition()
}
