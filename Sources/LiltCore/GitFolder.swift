import Foundation

/// Reads a repository's own files, so no `git` has to run.
public enum GitFolder {
    /// The branch checked out in the repository that holds `folder`, or nil outside a repository and on no branch.
    public static func branch(of folder: String) -> String? {
        var place = URL(fileURLWithPath: folder)
        while true {
            let mark = place.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: mark.path, isDirectory: &isFolder) {
                return head(isFolder.boolValue ? mark : linked(mark, from: place))
            }
            guard place.pathComponents.count > 1 else { return nil }
            place.deleteLastPathComponent()
        }
    }

    /// A worktree has a file that names the real folder.
    private static func linked(_ mark: URL, from place: URL) -> URL? {
        guard let text = try? String(contentsOf: mark, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
        return URL(fileURLWithPath: text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: place)
    }

    private static func head(_ git: URL?) -> String? {
        guard let git, let text = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8),
              text.hasPrefix("ref: refs/heads/") else { return nil }
        return text.dropFirst(16).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
