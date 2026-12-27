// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskPilot",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DiskPilotCore", targets: ["DiskPilotCore"]),
        .executable(name: "DiskPilot", targets: ["DiskPilot"]),
        .executable(name: "diskpilot-probe", targets: ["DiskPilotProbe"]),
    ],
    targets: [
        .target(
            name: "DiskPilotCore",
            path: "Sources/DiskPilotCore",
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DiskPilot",
            dependencies: ["DiskPilotCore"],
            path: "Sources/DiskPilot",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DiskPilotProbe",
            dependencies: ["DiskPilotCore"],
            path: "Sources/DiskPilotProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DiskPilotCoreTests",
            dependencies: ["DiskPilotCore", "DiskPilot"],
            path: "Tests/DiskPilotCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
