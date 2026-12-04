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
    dependencies: [
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.6.0")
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
            dependencies: [
                "HerdyCore",
                .product(name: "libwebp", package: "libwebp-Xcode")
            ],
            resources: [.copy("Resources/TechnologyLogos")],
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
        ),
        .testTarget(
            name: "HerdyAssistantTests",
            dependencies: ["HerdyCore", "HerdyApp"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
