import AquaEngine
import CoreImage
import UIKit

/// Маленькие копии кадра для миниатюр пресетов S11: уменьшение и рендер общим `CIContext` (Display P3).
/// Вызывать не на главном потоке.
enum PresetPreview {
    static func scaled(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let extent = image.extent
        let scale = min(1, maxSide / max(extent.width, extent.height, 1))
        return image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    static func render(_ image: CIImage, extent: CGRect) -> UIImage? {
        guard let cg = RenderContext.shared.createCGImage(image.cropped(to: extent), from: extent, format: .RGBA8,
                                                          colorSpace: RenderContext.displayP3) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Рендер `count` миниатюр в фоне. Отмена вызывающей задачи останавливает его между миниатюрами.
    static func renderAll(count: Int, _ render: @escaping @Sendable (Int) -> UIImage?) async -> [UIImage?] {
        let task = Task.detached(priority: .utility) {
            (0..<count).map { Task.isCancelled ? nil : render($0) }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// От чего зависят миниатюры пресетов S11, кроме самого кадра: смена значения при открытом листе отменяет
/// устаревший рендер и строит заново. Значения ползунков сюда не входят — пресет применяется поверх анализа файла.
struct PresetPreviewKey: Equatable, Sendable {
    var isReady = false
    var analysis: Analysis?
    var autoParams = Params()
}
