import Foundation

/// Words from a Liltlet, before they are drawn beside Lilt's own.
public enum LiltletText {
    /// One line without anything that moves, hides or reorders the letters around it, or nil when nothing is left.
    /// Letters that carry a heap of marks would reach over the lines above and below, so each keeps two.
    public static func clean(_ text: String, most: Int) -> String? {
        var scalars = String.UnicodeScalarView(), marks = 0
        for scalar in text.unicodeScalars.prefix(most * 8) {
            let properties = scalar.properties
            switch properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                scalars.append(" ")
                marks = 0
            case .format:
                // The joiners hold emoji and some scripts together. Everything else here is invisible or turns the line round.
                if scalar == "\u{200D}" || scalar == "\u{200C}" { scalars.append(scalar) }
            case .nonspacingMark, .enclosingMark:
                // The variation selectors say how an emoji looks, and are no marks one can see.
                let isSelector = properties.isVariationSelector
                if isSelector || marks < 2 { scalars.append(scalar) }
                if !isSelector { marks += 1 }
            case .surrogate, .unassigned, .privateUse:
                continue
            default:
                if !properties.isDefaultIgnorableCodePoint, scalar != "\u{2800}" { scalars.append(scalar) }
                marks = 0
            }
        }
        let words = String(scalars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        return words.count <= most ? words : words.prefix(most - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}
