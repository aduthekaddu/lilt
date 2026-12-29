import Foundation

/// How large the open island is: one design at three scales. Everything on an open page is scaled by
/// the same factor. Only what the notch sets keeps its size.
public enum OpenSize: String, CaseIterable, Sendable {
    case compact, standard, large

    public var factor: Double {
        switch self {
        case .compact: 0.9
        case .standard: 1
        case .large: 1.12
        }
    }

    /// A length on an open page that is `value` at Standard.
    public func scale(_ value: Double) -> Double { value * factor }
}

extension ActivityColor {
    /// `#RRGGBB`, the form `init(hex:)` reads. Components are clamped to 0...1.
    public var hex: String {
        func byte(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
