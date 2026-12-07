// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AquaEngine",
    // macOS нужен для `swift test` и для tools/engine-bench (этап 1).
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "AquaEngine", targets: ["AquaEngine"]),
    ],
    targets: [
        .target(name: "AquaEngine"),
        .testTarget(name: "AquaEngineTests", dependencies: ["AquaEngine"]),
    ]
)
