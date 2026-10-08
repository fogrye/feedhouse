// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "FeedHouseCore",
    platforms: [
        .iOS(.v26),
        .watchOS(.v26),
        .macOS(.v14),
    ],
    products: [
        .library(name: "FeedHouseCore", targets: ["FeedHouseCore"]),
    ],
    targets: [
        .target(name: "FeedHouseCore"),
        .testTarget(
            name: "FeedHouseCoreTests",
            dependencies: ["FeedHouseCore"],
            resources: [.process("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
