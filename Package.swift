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
        ),
        .executable(
            name: "DockFlipTests",
            targets: ["DockFlipTests"]
        )
    ],
    targets: [
        .target(
            name: "DockFlipCore",
            path: "Sources/DockFlipCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "DockFlip",
            dependencies: ["DockFlipCore"],
            path: "Sources/DockFlip"
        ),
        .executableTarget(
            name: "DockFlipTests",
            dependencies: ["DockFlipCore"],
            path: "Sources/DockFlipTests"
        )
    ]
)
