// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DockFlip",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "DockFlipCore",
            targets: ["DockFlipCore"]
        ),
        .executable(
            name: "DockFlip",
            targets: ["DockFlip"]
        )
    ],
    targets: [
        .target(
            name: "DockFlipCore",
            path: "Sources/DockFlipCore",
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "DockFlipApp",
            dependencies: ["DockFlipCore"],
            path: "Sources/DockFlipApp",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .executableTarget(
            name: "DockFlip",
            dependencies: ["DockFlipApp", "DockFlipCore"],
            path: "Sources/DockFlip",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "DockFlipCoreTests",
            dependencies: ["DockFlipCore"],
            path: "Tests/DockFlipCoreTests",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "DockFlipAppTests",
            dependencies: ["DockFlipApp", "DockFlipCore"],
            path: "Tests/DockFlipAppTests",
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        )
    ]
)
