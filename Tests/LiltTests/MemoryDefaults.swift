import Foundation

/// Preferences kept in memory. A real suite for each test leaves a file in ~/Library/Preferences
/// and an open folder in macOS's preferences service, and a few hundred of those stop every app
/// on the Mac from saving its settings.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func synchronize() -> Bool { true }
}
