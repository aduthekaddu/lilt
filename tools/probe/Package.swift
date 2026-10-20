// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "lilt-probe",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "lilt-probe", path: "Sources/lilt-probe")
    ],
    swiftLanguageModes: [.v5]
)
