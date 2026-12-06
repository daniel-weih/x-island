// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "x-island",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "x-island", targets: ["XIsland"])
    ],
    targets: [
        .executableTarget(
            name: "XIsland",
            resources: [
                .process("Resources")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
