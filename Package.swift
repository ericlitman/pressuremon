// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "pressuremon",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "PressuremonKit", targets: ["PressuremonKit"]),
        .executable(name: "Pressuremon", targets: ["PressuremonApp"]),
    ],
    targets: [
        .target(
            name: "CPressuremonCore",
            path: "Sources/CPressuremonCore",
            publicHeadersPath: "include",
            linkerSettings: [.unsafeFlags(["-L.build/blood", "-lpressuremon_core"])]
        ),
        .target(
            name: "PressuremonKit",
            dependencies: ["CPressuremonCore"],
            path: "Sources/PressuremonKit",
            resources: [.copy("Resources/HardwareCatalog")],
            swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]
        ),
        .executableTarget(
            name: "PressuremonApp",
            dependencies: ["PressuremonKit"],
            path: "Sources/PressuremonApp",
            swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]
        ),
        .testTarget(
            name: "PressuremonTests",
            dependencies: ["PressuremonApp", "PressuremonKit"],
            path: "Tests/pressuremonTests",
            exclude: ["Fixtures"],
            swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]
        ),
    ]
)
