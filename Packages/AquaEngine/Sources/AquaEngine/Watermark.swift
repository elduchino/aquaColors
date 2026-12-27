import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// Водяной знак версии Free: надпись (название приложения) в правом нижнем углу кадра, полупрозрачная,
/// размер — доля короткой стороны. Один рендерер для превью фото, экспорта фото и кадров видео
/// (`FrameRenderer`): знак на превью выглядит так же, как на экспорте, при любом размере кадра.
///
/// Надпись растеризуется один раз на размер шрифта (CoreText → `CGImage`, кэш), кадр видео только
/// накладывает готовую картинку.
public final class Watermark: @unchecked Sendable {
    public let text: String

    /// Высота шрифта — доля короткой стороны кадра (этап 6.5: 0.045 → 0.036, знак не спорит с деталями кадра).
    public static let fontFraction = 0.036
    /// Отступ от правого и нижнего края — доля короткой стороны.
    public static let marginFraction = 0.03
    /// Непрозрачность надписи.
    public static let opacity = 0.6
    /// Надпись не шире этой доли ширины кадра (длинное название на узком кадре уменьшается).
    static let maxWidthFraction = 0.6

    private let lock = NSLock()
    private var cache: [Int: CGImage] = [:]

    public init(text: String) {
        self.text = text
    }

    /// Кадр со знаком. Пустой или бесконечный кадр не меняется.
    public func apply(to image: CIImage) -> CIImage {
        guard let (mark, origin) = placed(in: image.extent) else { return image }
        return CIImage(cgImage: mark)
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
            .composited(over: image)
    }

    /// Где окажется знак (координаты Core Image, начало внизу слева). Для тестов и проверки положения.
    public func frame(in extent: CGRect) -> CGRect? {
        guard let (mark, origin) = placed(in: extent) else { return nil }
        return CGRect(origin: origin, size: CGSize(width: mark.width, height: mark.height))
    }

    private func placed(in extent: CGRect) -> (CGImage, CGPoint)? {
        guard !text.isEmpty, !extent.isInfinite, !extent.isEmpty else { return nil }
        let short = min(extent.width, extent.height)
        var fontSize = max(6, (short * Self.fontFraction).rounded())
        guard var mark = textImage(fontSize: Int(fontSize)) else { return nil }
        let maxWidth = extent.width * Self.maxWidthFraction
        if CGFloat(mark.width) > maxWidth {
            fontSize = max(6, (fontSize * maxWidth / CGFloat(mark.width)).rounded(.down))
            guard let smaller = textImage(fontSize: Int(fontSize)) else { return nil }
            mark = smaller
        }
        let margin = (short * Self.marginFraction).rounded()
        let origin = CGPoint(x: (extent.maxX - margin - CGFloat(mark.width)).rounded(), y: (extent.minY + margin).rounded())
        return (mark, origin)
    }

    /// Белая надпись с мягкой тенью (читается и на светлом песке), прозрачный фон. Кэш по размеру шрифта.
    func textImage(fontSize: Int) -> CGImage? {
        if let cached = lock.withLock({ cache[fontSize] }) { return cached }
        let size = CGFloat(fontSize)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: Self.opacity),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pad = (size * 0.25).rounded(.up)
        let w = Int((width + pad * 2).rounded(.up)), h = Int((ascent + descent + pad * 2).rounded(.up))
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setShadow(offset: .zero, blur: size * 0.12, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        context.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { return nil }
        lock.withLock {
            if cache.count > 8 { cache.removeAll() }
            cache[fontSize] = image
        }
        return image
    }
}
