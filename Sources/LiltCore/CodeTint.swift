import Foundation

/// Finds the words of a line of code that an editor would colour. It reads one line at a time and knows no grammar, so it
/// is quick, and it never changes the text.
public enum CodeTint {
    public enum Kind: Sendable { case keyword, string, number, comment, name }

    public struct Run: Equatable, Sendable {
        public var range: Range<String.Index>
        public var kind: Kind
    }

    /// Longer lines are made by machines. What comes after this many letters keeps the text's own colour.
    static let maximumLetters = 400

    /// - Parameter file: The file the line is in. Its ending tells the language.
    public static func runs(in line: String, of file: String) -> [Run] {
        guard let language = Language(file: file) else { return [] }
        let end = line.index(line.startIndex, offsetBy: maximumLetters, limitedBy: line.endIndex) ?? line.endIndex
        var reader = Reader(line: line, end: end, language: language)
        return reader.read()
    }

    enum Language {
        /// Swift, C, JavaScript, Go, Rust and the many that look like them.
        case braces
        case python, shell, data, sql, markup, style

        init?(file: String) {
            let name = AgentText.fileName(file).lowercased()
            switch name {
            case "dockerfile", "makefile", "gemfile", "rakefile", "podfile", "fastfile", ".zshrc", ".bashrc", ".zprofile", ".profile": self = .shell; return
            case ".env", ".gitignore", ".gitconfig", ".editorconfig": self = .data; return
            default: break
            }
            switch (name as NSString).pathExtension {
            case "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "cs", "java", "kt", "kts", "scala", "groovy", "gradle", "go", "rs", "dart", "zig",
                 "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "php", "proto", "metal", "glsl", "graphql", "sol": self = .braces
            case "py", "pyi", "rb", "ex", "exs", "r", "jl", "nim": self = .python
            case "sh", "bash", "zsh", "fish", "command", "mk", "tf", "nix", "ps1": self = .shell
            case "json", "jsonc", "json5", "yml", "yaml", "toml", "ini", "cfg", "conf", "env", "properties", "lock", "strings", "xcconfig": self = .data
            case "sql", "lua", "hs", "elm": self = .sql
            case "html", "htm", "xml", "svg", "plist", "vue", "svelte", "astro", "entitlements", "storyboard", "xib": self = .markup
            case "css", "scss", "sass", "less": self = .style
            default: return nil
            }
        }

        var comments: [String] {
            switch self {
            case .braces: ["//"]
            case .python, .shell, .data: ["#"]
            case .sql: ["--"]
            case .markup, .style: []
            }
        }

        func isKeyword(_ word: String) -> Bool {
            switch self {
            case .braces: Self.common.contains(word) || Self.braceWords.contains(word)
            case .python: Self.common.contains(word) || Self.pythonWords.contains(word)
            case .shell: Self.shellWords.contains(word)
            case .data: ["true", "false", "null", "yes", "no"].contains(word)
            case .sql: Self.sqlWords.contains(word.lowercased())
            case .markup, .style: false
            }
        }

        /// In most languages these are the same.
        private static let common: Set<String> = ["if", "else", "for", "while", "in", "is", "as", "return", "break", "continue", "import", "from", "class",
                                                  "try", "true", "false", "nil", "null", "None", "True", "False", "self", "super", "async", "await", "yield", "with", "do", "not", "and", "or"]
        private static let braceWords: Set<String> = [
            "func", "function", "fn", "fun", "def", "let", "var", "val", "const", "static", "final", "struct", "enum", "protocol", "interface", "trait", "impl", "extension", "actor", "module",
            "namespace", "package", "type", "typealias", "typedef", "public", "private", "internal", "fileprivate", "protected", "open", "override", "init", "deinit", "guard", "switch",
            "case", "default", "where", "throw", "throws", "rethrows", "catch", "finally", "defer", "repeat", "inout", "mutating", "lazy", "weak", "unowned", "some", "any", "new", "delete", "this",
            "Self", "void", "int", "float", "double", "bool", "char", "long", "short", "unsigned", "signed", "string", "number", "boolean", "export", "extends", "implements", "typeof", "instanceof",
            "of", "undefined", "match", "mut", "pub", "use", "mod", "crate", "unsafe", "move", "ref", "dyn", "go", "chan", "map", "range", "select", "abstract", "virtual", "template", "using",
            "goto", "sizeof", "volatile", "extern", "inline", "get", "set", "willSet", "didSet", "associatedtype", "subscript", "operator", "isolated", "nonisolated", "sending", "readonly", "declare",
        ]
        private static let pythonWords: Set<String> = ["def", "elif", "except", "finally", "raise", "lambda", "pass", "global", "nonlocal", "del", "assert", "match", "case", "end", "module",
                                                       "require", "then", "unless", "begin", "rescue", "ensure", "function", "when", "attr_reader", "attr_accessor"]
        private static let shellWords: Set<String> = ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac", "function", "return", "export", "local", "set", "unset",
                                                      "exit", "source", "echo", "cd", "sudo", "FROM", "RUN", "COPY", "ENV", "WORKDIR", "CMD", "ENTRYPOINT", "ARG", "EXPOSE", "resource", "variable", "true", "false"]
        private static let sqlWords: Set<String> = ["select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create", "alter", "drop", "table", "index", "view", "join", "left",
                                                    "right", "inner", "outer", "on", "and", "or", "not", "null", "as", "order", "by", "group", "having", "limit", "primary", "key", "references", "default",
                                                    "unique", "begin", "commit", "with", "case", "when", "then", "else", "end", "local", "function", "if", "for", "do", "return", "nil", "true", "false"]
    }

    private struct Reader {
        let line: String, end: String.Index
        let language: Language
        var place: String.Index
        var runs: [Run] = []

        init(line: String, end: String.Index, language: Language) {
            (self.line, self.end, self.language) = (line, end, language)
            place = line.startIndex
        }

        private func starts(_ mark: String, at index: String.Index? = nil) -> Bool { line[(index ?? place)..<end].hasPrefix(mark) }
        private var before: Character? { place > line.startIndex ? line[line.index(before: place)] : nil }

        private mutating func take(to index: String.Index, _ kind: Kind) {
            if index > place { runs.append(Run(range: place..<index, kind: kind)) }
            place = index
        }

        /// Where the first of these marks after `index` ends, or the end of the line.
        private func after(_ mark: String, from index: String.Index) -> String.Index {
            index < end ? line.range(of: mark, range: index..<end)?.upperBound ?? end : end
        }

        mutating func read() -> [Run] {
            let hasBlocks = language == .braces || language == .style
            place = line[..<end].firstIndex { !$0.isWhitespace } ?? end
            // A line in the middle of a long comment, as every editor writes them.
            if hasBlocks, starts("*"), !starts("**"), line.index(after: place) == end || " /".contains(line[line.index(after: place)]) {
                take(to: end, .comment)
                return runs
            }
            var isFirst = true
            while place < end {
                let sign = line[place]
                if hasBlocks, starts("/*") {
                    take(to: after("*/", from: line.index(place, offsetBy: 2, limitedBy: end) ?? end), .comment)
                } else if language == .markup, starts("<!--") {
                    take(to: after("-->", from: place), .comment)
                } else if let mark = language.comments.first(where: { starts($0) }), mark != "#" || before.map(\.isWhitespace) ?? true {
                    take(to: end, .comment)
                } else if sign == "\"" || sign == "`" || sign == "'" {
                    string(sign)
                } else if sign.isNumber {
                    let stop = line[place..<end].firstIndex { !($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") } ?? end
                    take(to: stop, .number)
                } else if sign.isLetter || sign == "_" || sign == "@" || sign == "#" || sign == "$" {
                    word(isFirst: isFirst)
                } else {
                    place = line.index(after: place)
                }
                isFirst = false
            }
            return runs
        }

        private mutating func string(_ quote: Character) {
            let mark = starts(String(repeating: String(quote), count: 3)) ? String(repeating: String(quote), count: 3) : String(quote)
            var index = line.index(place, offsetBy: mark.count)
            while index < end, !starts(mark, at: index) {
                index = line[index] == "\\" ? line.index(index, offsetBy: 2, limitedBy: end) ?? end : line.index(after: index)
            }
            let isClosed = index < end
            // An apostrophe in words, or a lifetime of Rust.
            if quote == "'", !isClosed || before.map({ $0.isLetter || $0.isNumber || $0 == "&" || $0 == "<" }) == true { return place = line.index(after: place) }
            let stop = isClosed ? line.index(index, offsetBy: mark.count) : end
            let isKey = language == .data && line[stop..<end].first { $0 != " " } == ":"
            take(to: stop, isKey ? .name : .string)
        }

        private mutating func word(isFirst: Bool) {
            let start = place, sign = line[place]
            let more: Set<Character> = language == .data || language == .style || language == .markup ? ["_", "-", "."] : ["_"]
            let stop = line[line.index(after: start)..<end].firstIndex { !($0.isLetter || $0.isNumber || more.contains($0)) } ?? end
            let text = String(line[start..<stop]), next = line[stop..<end].first { $0 != " " }
            let isName = switch language {
            case .data: isFirst && (next == ":" || next == "=")
            case .style: next == ":" && !text.hasPrefix("#")
            case .markup: before == "<" || before == "/" || next == "="
            case .shell: false
            default: sign.isUppercase && text.contains(where: \.isLowercase)
            }
            // `.map`, and `string:` as the name of an argument or a key.
            let isPlain = language == .braces && (before == "." || next == ":" && !["default", "public", "private", "protected"].contains(text))
            if text.count > 1 && (sign == "@" || sign == "#" && language == .braces) || !isPlain && language.isKeyword(text) { take(to: stop, .keyword) }
            else if language == .shell && sign == "$" || isName { take(to: stop, .name) }
            else { place = stop }
        }
    }
}
