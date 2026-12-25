import Foundation

/// Preferences that never reach the disk. macOS keeps an empty file in ~/Library/Preferences for
/// every named suite a test uses, even after the test removes it.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    private var fallbacks: [String: Any] = [:]

    init() {
        super.init(suiteName: nil)!
    }

    override func register(defaults: [String: Any]) { fallbacks.merge(defaults) { $1 } }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func object(forKey key: String) -> Any? { values[key] ?? fallbacks[key] }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
}
