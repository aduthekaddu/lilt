// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lilt",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lilt", targets: ["Lilt"]),
        .executable(name: "LiltCLI", targets: ["LiltCLI"]),
        .executable(name: "LiltMediaBridge", targets: ["LiltMediaBridge"]),
    ],
    targets: [
        .target(name: "LiltCore", path: "Sources/LiltCore"),
        .executableTarget(
            name: "Lilt",
            dependencies: ["LiltCore"],
            path: "Sources/Lilt",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "LiltMediaBridge",
            path: "Sources/LiltMediaBridge",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "LiltCLI",
            dependencies: ["LiltCore"],
            path: "Sources/lilt-cli",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "LiltCoreTests", dependencies: ["LiltCore"], path: "Tests/LiltCoreTests"),
    ]
)
