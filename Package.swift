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
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1")
    ],
    targets: [
        .executableTarget(
            name: "VergeGlass",
            dependencies: ["Yams"],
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
