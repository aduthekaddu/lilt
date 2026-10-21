import Foundation

/// How large the open island is. Every open page is scaled by the same factor and rounded to
/// whole points; Standard is the original size, unrounded.
public enum OpenSize: String, CaseIterable, Sendable {
    case compact, standard, large

    public var factor: Double {
        switch self {
        case .compact: 0.9
        case .standard: 1
        case .large: 1.12
        }
    }

    public func scale(_ value: Double) -> Double {
        self == .standard ? value : (value * factor).rounded()
    }
}

extension ActivityColor {
    /// `#RRGGBB`, the form `init(hex:)` reads. Components are clamped to 0...1.
    public var hex: String {
        func byte(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
