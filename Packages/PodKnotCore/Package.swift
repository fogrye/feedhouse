// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PodKnotCore",
    platforms: [
        .iOS(.v26),
        .watchOS(.v26),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PodKnotCore", targets: ["PodKnotCore"]),
    ],
    targets: [
        .target(name: "PodKnotCore"),
        .testTarget(
            name: "PodKnotCoreTests",
            dependencies: ["PodKnotCore"],
            resources: [.process("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
