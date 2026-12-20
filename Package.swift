// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VergeGlass",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "VergeGlass", targets: ["VergeGlass"])
    ],
    targets: [
        .executableTarget(
            name: "VergeGlass",
            path: "Sources/VergeGlass",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "VergeGlassTests",
            dependencies: ["VergeGlass"],
            path: "Tests/VergeGlassTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
