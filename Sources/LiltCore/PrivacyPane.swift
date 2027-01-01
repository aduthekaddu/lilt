import Foundation

/// What System Settings > Privacy & Security calls a permission, which changed twice within a year.
public enum PrivacyPane {
    /// The permission an app needs to answer keys in place of macOS.
    public static func answeringKeys(on system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        switch (system.majorVersion, system.minorVersion) {
        case (...26, _): "Accessibility"
        case (27, ..<3): "Device Control and Data Access"
        // There is an Accessibility again since then, for assistive technology alone.
        default: "System & App Protection Override"
        }
    }
}
