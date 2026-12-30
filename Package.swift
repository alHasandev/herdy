// swift-tools-version: 6.1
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
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.6.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/a2ui-project/a2ui.git", revision: "53a931343970b374ee4a213ef036282afd5f27b4"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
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
                .product(name: "libwebp", package: "libwebp-Xcode"),
                .product(name: "A2UISwiftCore", package: "a2ui"),
                .product(name: "A2UISwiftUI", package: "a2ui"),
                .product(name: "BasicCatalogSwiftUI", package: "a2ui"),
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            resources: [
                .copy("Resources/TechnologyLogos"),
                .copy("Resources/Branding")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "HerdyCLI",
            dependencies: [
                "HerdyCore",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log")
            ],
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
