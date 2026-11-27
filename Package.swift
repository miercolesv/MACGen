// swift-tools-version: 6.0
import PackageDescription

// Release builds (`swift build -c release`, or the Release configuration in Xcode)
// compile with -O and whole-module optimization. The flags are spelled out here
// so they also apply when the package is built in other configurations on purpose.
let releaseSettings: [SwiftSetting] = [
    .unsafeFlags(["-O", "-wmo"], .when(configuration: .release)),
]

let package = Package(
    name: "MACGen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MACGenCore", targets: ["MACGenCore"]),
        .executable(name: "macgen", targets: ["macgen"]),
        .executable(name: "MACGenApp", targets: ["MACGenApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Core: registry access, filtering, generation, formatting, brand matching.
        .target(
            name: "MACGenCore",
            resources: [.copy("Resources/brands.txt")],
            swiftSettings: releaseSettings,
            plugins: [.plugin(name: "OUIRegistryPlugin")]
        ),

        // Build-time converter: IEEE CSVs -> compact binary registry resource.
        .executableTarget(
            name: "OUIRegistryBuilder",
            swiftSettings: releaseSettings
        ),
        .plugin(
            name: "OUIRegistryPlugin",
            capability: .buildTool(),
            dependencies: ["OUIRegistryBuilder"]
        ),

        // Command-line tool.
        .executableTarget(
            name: "macgen",
            dependencies: [
                "MACGenCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: releaseSettings
        ),

        // SwiftUI app.
        .executableTarget(
            name: "MACGenApp",
            dependencies: ["MACGenCore"],
            swiftSettings: releaseSettings
        ),

        .testTarget(
            name: "MACGenCoreTests",
            dependencies: ["MACGenCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
