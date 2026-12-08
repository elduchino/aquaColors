// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AquaEngine",
    // macOS нужен для `swift test` и для tools/engine-bench.
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "AquaEngine", targets: ["AquaEngine"]),
        // Синтетические кадры (ColorChecker под «водой») и ΔE2000 — для тестов и engine-bench.
        // Приложение эту библиотеку не подключает.
        .library(name: "AquaEngineTestSupport", targets: ["AquaEngineTestSupport"]),
        // Видео: таймлайн анализа по сценам, композиция (превью, split), экспорт. AVFoundation
        // нужен только здесь — движок фото от него не зависит.
        .library(name: "AquaVideo", targets: ["AquaVideo"]),
    ],
    targets: [
        .target(name: "AquaEngine"),
        .target(name: "AquaEngineTestSupport", dependencies: ["AquaEngine"]),
        .target(name: "AquaVideo", dependencies: ["AquaEngine"]),
        .testTarget(name: "AquaEngineTests", dependencies: ["AquaEngine", "AquaEngineTestSupport"]),
        .testTarget(name: "AquaVideoTests", dependencies: ["AquaVideo", "AquaEngine", "AquaEngineTestSupport"]),
    ]
)
