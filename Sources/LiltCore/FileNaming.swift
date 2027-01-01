import Foundation

/// Finder-style names that never collide: `report.txt`, `report 2.txt`, `report 3.txt`.
/// Comparisons ignore case, as the default APFS volume does.
public enum FileNaming {
    /// `name` for 1, otherwise `n` inserted before the extension.
    public static func numbered(_ name: String, _ n: Int) -> String {
        guard n > 1 else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        return ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
    }

    /// One distinct name per input, in order: the first of each name keeps it, later ones are numbered.
    public static func uniqueNames(_ names: [String]) -> [String] {
        var taken = Set<String>()
        return names.map { name in
            var n = 1
            while !taken.insert(numbered(name, n).lowercased()).inserted { n += 1 }
            return numbered(name, n)
        }
    }
}
