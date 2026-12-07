// swift-tools-version: 6.0
import PackageDescription

// macOS-утилита для оценки движка на папке кадров: index.html «до | после».
// Запуск: см. CLAUDE.md, раздел «engine-bench».
let package = Package(
    name: "engine-bench",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/AquaEngine"),
    ],
    targets: [
        .executableTarget(
            name: "engine-bench",
            dependencies: [
                .product(name: "AquaEngine", package: "AquaEngine"),
                .product(name: "AquaEngineTestSupport", package: "AquaEngine"),
            ]
        ),
    ]
)
