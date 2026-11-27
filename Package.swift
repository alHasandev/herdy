// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Herdy",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "HerdyCore",
            targets: ["HerdyCore"]
        ),
        .executable(
            name: "HerdyApp",
            targets: ["HerdyApp"]
        ),
        .executable(
            name: "herdy",
            targets: ["HerdyCLI"]
        )
    ],
    targets: [
        .target(
            name: "HerdyCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "HerdyApp",
            dependencies: ["HerdyCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "HerdyCLI",
            dependencies: ["HerdyCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "HerdyCoreTests",
            dependencies: ["HerdyCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
