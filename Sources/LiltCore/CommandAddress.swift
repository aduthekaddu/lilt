import Foundation

/// Which process a command notification is for. Distributed notifications reach every
/// listener, so a sender that means one instance names its process identifier under `key`.
public enum CommandAddress {
    public static let key = "pid"
    public static let environmentVariable = "LILT_PID"

    /// True when a notification with this userInfo is for process `pid`: it names no process,
    /// or names this one. A value that is not a process identifier is for nobody.
    public static func isFor(_ pid: Int32, userInfo: [AnyHashable: Any]?) -> Bool {
        guard let value = userInfo?[key] else { return true }
        return target(value) == pid
    }

    /// Reads a process identifier from a command-line or environment value.
    public static func parse(_ text: String) -> Int32? {
        guard let pid = Int32(text.trimmingCharacters(in: .whitespaces)), pid > 0 else { return nil }
        return pid
    }

    private static func target(_ value: Any) -> Int32? {
        switch value {
        case let text as String:
            return parse(text)
        // `true` is an NSNumber too, and reads as 1.
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            let pid = number.int64Value
            return Double(pid) == number.doubleValue && pid > 0 && pid <= Int64(Int32.max) ? Int32(pid) : nil
        default:
            return nil
        }
    }
}
