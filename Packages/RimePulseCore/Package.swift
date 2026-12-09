// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RimePulseCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "RimePulseCore",
            targets: ["RimePulseCore"]
        )
    ],
    targets: [
        .target(
            name: "RimePulseCore"
        ),
        .testTarget(
            name: "RimePulseCoreTests",
            dependencies: ["RimePulseCore"]
        )
    ]
)
