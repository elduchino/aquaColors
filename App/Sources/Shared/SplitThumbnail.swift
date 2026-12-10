import AquaEngine
import CoreImage
import UIKit

/// Миниатюра «до / после» (Add Preset, S14): слева оригинал, справа результат, белая линия посередине.
/// Рендер общим `CIContext`, Display P3. Вызывать не на главном потоке.
enum SplitThumbnail {
    static func make(original: CIImage, result: CIImage, maxSide: CGFloat) -> UIImage? {
        let extent = original.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let scale = min(1, maxSide / max(extent.width, extent.height))
        func fit(_ image: CIImage) -> CIImage {
            image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let size = CGSize(width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
        let mid = (size.width / 2).rounded()
        let line = CIImage(color: .white).cropped(to: CGRect(x: mid - 1, y: 0, width: 2, height: size.height))
        let right = fit(result).cropped(to: CGRect(x: mid, y: 0, width: size.width - mid, height: size.height))
        let output = line.composited(over: right.composited(over: fit(original)))
        guard let cgImage = RenderContext.shared.createCGImage(output, from: CGRect(origin: .zero, size: size),
                                                               format: .RGBA8, colorSpace: RenderContext.displayP3) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
