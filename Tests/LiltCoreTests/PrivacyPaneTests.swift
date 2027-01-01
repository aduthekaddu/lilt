import Foundation
import Testing
@testable import LiltCore

@Suite("Privacy pane")
struct PrivacyPaneTests {
    @Test(arguments: [
        (14, 0, "Accessibility"), (26, 4, "Accessibility"), (27, 0, "Device Control and Data Access"), (27, 2, "Device Control and Data Access"),
        (27, 3, "System & App Protection Override"), (28, 0, "System & App Protection Override"),
    ])
    func itHasTheNameOfItsSystem(_ major: Int, _ minor: Int, _ name: String) {
        #expect(PrivacyPane.answeringKeys(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)) == name)
    }
}
