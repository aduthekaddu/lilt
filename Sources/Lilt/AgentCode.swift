import LiltCore
import SwiftUI

extension CodeTint.Kind {
    var color: Color {
        switch self {
        case .keyword: Color(red: 0.80, green: 0.70, blue: 1.00)
        case .string: Color(red: 1.00, green: 0.80, blue: 0.56)
        case .number: Color(red: 0.56, green: 0.84, blue: 1.00)
        case .name: Color(red: 0.58, green: 0.90, blue: 0.86)
        case .comment: Color.white.opacity(0.45)
        }
    }
}

extension Text {
    enum CodeUse {
        /// A line that stays, beside those that change.
        case around
        case shown
        /// A request, where every letter stands out the same: what looks like a comment may run.
        case asked
    }

    /// Lines of a file or a command, coloured as in an editor. The letters and their places are those of the plain text.
    init(code: String, of file: String, as use: CodeUse = .shown) {
        var all = AttributedString()
        for (index, line) in code.replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n").enumerated() {
            var text = AttributedString(line)
            for run in CodeTint.runs(in: line, of: file) where !(use == .asked && run.kind == .comment) {
                guard let range = Range(run.range, in: text) else { continue }
                text[range].foregroundColor = run.kind.color.opacity(use == .around ? 0.6 : 1)
            }
            if index > 0 { all += AttributedString("\n") }
            all += text
        }
        self.init(all)
    }
}
