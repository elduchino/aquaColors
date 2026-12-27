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
}
