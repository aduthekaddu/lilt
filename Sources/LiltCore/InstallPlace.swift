import Foundation

/// Where Lilt runs from. The login item and the link to the `lilt` command are made for that place,
/// so they can stop working when Lilt goes from it.
public enum InstallPlace {
    /// The place Lilt should be moved out of, under a name that is the same at each launch, or nil
    /// where it can stay. `landingFolders` are the folders where downloads land, which get cleared out.
    ///
    /// Any other folder was chosen by someone, such as Applications or a developer's build folder.
    public static func toLeave(app: URL, landingFolders: [URL]) -> String? {
        // Until a downloaded app is moved in Finder, macOS runs it from a read-only folder with a new
        // random name at each launch (App Translocation).
        let translocation = "AppTranslocation"
        if app.pathComponents.contains(translocation) { return translocation }
        let folder = app.deletingLastPathComponent().standardizedFileURL.path
        return landingFolders.contains { $0.standardizedFileURL.path == folder } ? folder : nil
    }
}
