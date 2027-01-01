import Foundation
import Testing
import LiltCore

@Suite("Install place")
struct InstallPlaceTests {
    private static let home = URL(fileURLWithPath: "/Users/ada", isDirectory: true)
    private static let landingFolders = [home.appendingPathComponent("Downloads"), home.appendingPathComponent("Desktop")]

    private func toLeave(_ app: String) -> String? {
        InstallPlace.toLeave(app: URL(fileURLWithPath: app, isDirectory: true), landingFolders: Self.landingFolders)
    }

    @Test(arguments: ["/Applications/Lilt.app", "/Applications/Utilities/Lilt.app", "/Users/ada/Applications/Lilt.app",
                      "/Users/ada/code/lilt/build/Lilt.app", "/Users/ada/code/lilt/.build/debug",
                      "/Users/ada/Downloads/lilt-main/build/Lilt.app", "/tmp/copy/Lilt.app", "/Volumes/Tools/Lilt.app"])
    func aFolderSomeoneChoseIsFine(app: String) {
        #expect(toLeave(app) == nil)
    }

    @Test func whereDownloadsLandIsNoPlaceToStay() {
        let downloads = toLeave("/Users/ada/Downloads/Lilt.app")
        let desktop = toLeave("/Users/ada/Desktop/Lilt.app")
        #expect(downloads != nil && desktop != nil)
        #expect(downloads != desktop)
    }

    /// macOS makes up a new folder at each launch of a downloaded app that was never moved.
    @Test func aRandomFolderOfMacOSIsOnePlaceAtEveryLaunch() {
        let first = toLeave("/private/var/folders/zz/abc123/T/AppTranslocation/11111111-AAAA-4AAA-8AAA-000000000001/d/Lilt.app")
        let second = toLeave("/private/var/folders/zz/abc123/T/AppTranslocation/22222222-BBBB-4BBB-8BBB-000000000002/d/Lilt.app")
        #expect(first != nil)
        #expect(first == second)
    }
}
