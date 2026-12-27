import Foundation

/// Preferences kept in memory. A real suite for each test leaves a file in ~/Library/Preferences
/// and an open folder in macOS's preferences service, and a few hundred of those stop every app
/// on the Mac from saving its settings.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var fallbacks: [String: Any] = [:]

    init() {
        super.init(suiteName: nil)!
    }

    override func register(defaults: [String: Any]) { lock.withLock { fallbacks.merge(defaults) { $1 } } }
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] ?? fallbacks[key] } }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
    override func persistentDomain(forName domainName: String) -> [String: Any]? { lock.withLock { values } }
    override func synchronize() -> Bool { true }
}
