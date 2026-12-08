// swift-tools-version: 6.0
import PackageDescription

// macOS-утилита для оценки видео: папка роликов → index.html (кадры «до | после», таймлайн, мерцание,
// замеры) и экспортированные MP4. Запуск: см. CLAUDE.md, раздел «video-bench».
let package = Package(
    name: "video-bench",
    // macOS 27: бинарник SwiftPM помечается SDK, равным минимальной версии; при SDK 14 AVFoundation отдаёт
    // HLG-кадры в старой шкале (не как приложение, собранное Xcode с SDK 27). Утилита должна видеть то же, что приложение.
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "../../Packages/AquaEngine"),
    ],
    targets: [
        .executableTarget(
            name: "video-bench",
            dependencies: [
                .product(name: "AquaEngine", package: "AquaEngine"),
                .product(name: "AquaVideo", package: "AquaEngine"),
                .product(name: "AquaEngineTestSupport", package: "AquaEngine"),
            ]
        ),
    ]
)
