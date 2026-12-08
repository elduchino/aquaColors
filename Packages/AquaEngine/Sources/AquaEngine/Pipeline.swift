import CoreImage

/// `CIImage` + `Params` + `Analysis` → `CIImage`. Один и тот же код для фото и кадра видео.
///
/// Цветовые инструменты (от Color Correction до Saturation) считаются одной функцией цвета
/// и запекаются в 3D LUT (`ColorCube`); пространственные — встроенными фильтрами Core Image
/// с радиусами в долях длинной стороны кадра, поэтому превью на уменьшенной копии
/// и экспорт в полном размере выглядят одинаково.
///
/// Фактические проходы:
/// 1. LUT: Color Correction (+ остальные цветовые инструменты, если локального контраста нет);
/// 2. локальный контраст (часть Color Correction, сила `analysis.localContrast × min(CC/0.5, 1)`);
/// 3. LUT: Exposure → Highlights → Shadows → Black Point → Contrast → Brightness → Hue → Saturation;
/// 4. Sharpness (`CISharpenLuminance`); 5. Vignette (`CIVignetteEffect`).
/// Объединение LUT не меняет результат: внутри функции цвета шаги идут в том же порядке.
public struct Pipeline: Sendable {
    /// Порядок применения фильтров (раздел 8 ТЗ). Не зависит от порядка касаний.
    public static let order: [Tool] = [
        .colorCorrection,
        .exposure,
        .highlights,
        .shadows,
        .blackPoint,
        .contrast,
        .brightness,
        .hue,
        .saturation,
        .sharpness,
        .vignette,
    ]

    /// Инструменты, которые считаются внутри LUT.
    static let colorTools: Set<Tool> = [
        .colorCorrection, .exposure, .highlights, .shadows, .blackPoint,
        .contrast, .brightness, .hue, .saturation,
    ]

    /// Радиус локального контраста — доля длинной стороны кадра.
    static let localContrastRadius = 0.02
    /// Радиус резкости — доля длинной стороны (≈ 2.4 px на 12 МП).
    static let sharpnessRadius = 0.0006
    /// Внутренний радиус виньетки — доля половины диагонали.
    static let vignetteRadius = 0.75

    public init() {}

    /// Инструменты, которые изменят кадр, в порядке применения.
    /// Нейтральные пропускаются, чтобы оригинал оставался пиксель-в-пиксель.
    public func activeStages(for params: Params) -> [Tool] {
        Self.order.filter { params[$0] != $0.defaultValue }
    }

    /// Без анализа кадра Color Correction ничего не меняет (`Analysis.identity`).
    public func apply(_ params: Params, to image: CIImage) -> CIImage {
        apply(params, analysis: .identity, to: image)
    }

    public func apply(_ params: Params, analysis: Analysis, to image: CIImage) -> CIImage {
        apply(params, blending: analysis, analysis, weight: 0, to: image)
    }

    /// Кадр видео между двумя ключевыми кадрами: шаг Color Correction считается LUT каждой модели,
    /// результаты смешиваются с весом `weight` (0 — только `a`, 1 — только `b`); сила локального
    /// контраста интерполируется. Так LUT строятся только на ключевых кадрах (их немного и они
    /// в кэше), а кадры между ними меняются плавно. При `weight` = 0 или `a == b` — ровно
    /// `apply(params, analysis: a, to:)`. Решение этапа 2, см. CLAUDE.md «AquaVideo».
    public func apply(_ params: Params, blending a: Analysis, _ b: Analysis, weight: Double, to image: CIImage) -> CIImage {
        let stages = Set(activeStages(for: params))
        guard !stages.isEmpty else { return image }
        let extent = image.extent
        let longSide = extent.isInfinite ? 1000 : max(extent.width, extent.height)
        var result = image
        let w = (a == b || weight.isNaN) ? 0 : min(max(weight, 0), 1)

        let correction = stages.contains(.colorCorrection)
        let tone = !stages.subtracting([.colorCorrection]).intersection(Self.colorTools).isEmpty
        // Локальный контраст (тон) выходит на полную силу уже при CC = 0.5: тональное улучшение
        // заметно и при осторожной цветовой коррекции; при CC = 0 его нет (оригинал).
        let localContrast = a.localContrast + (b.localContrast - a.localContrast) * w
        let contrastAmount = correction ? localContrast * min(params[.colorCorrection] / 0.5, 1) : 0

        // Шаг Color Correction (и тон, если локального контраста нет) для модели a, b или их смеси.
        func cube(correction: Bool, tone: Bool, _ input: CIImage) -> CIImage {
            let first = self.cube(params, a, correction: correction, tone: tone, input)
            guard correction, w > 0 else { return first }
            if w >= 1 { return self.cube(params, b, correction: correction, tone: tone, input) }
            let second = self.cube(params, b, correction: correction, tone: tone, input)
            return second.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: first, kCIInputTimeKey: 1 - w,
            ])
        }

        if contrastAmount > 0.005 {
            result = cube(correction: true, tone: false, result)
            result = self.localContrast(result, amount: contrastAmount, radius: longSide * Self.localContrastRadius)
            if tone { result = self.cube(params, a, correction: false, tone: true, result) }
        } else if correction || tone {
            result = cube(correction: correction, tone: tone, result)
        }

        if stages.contains(.sharpness) {
            let filter = CIFilter(name: "CISharpenLuminance")!
            filter.setValue(result.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(params[.sharpness], forKey: kCIInputSharpnessKey)
            filter.setValue(max(longSide * Self.sharpnessRadius, 0.1), forKey: kCIInputRadiusKey)
            result = filter.outputImage!
        }
        if stages.contains(.vignette), !extent.isInfinite {
            let filter = CIFilter(name: "CIVignetteEffect")!
            filter.setValue(result.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            let halfDiagonal = hypot(extent.width, extent.height) / 2
            filter.setValue(halfDiagonal * Self.vignetteRadius, forKey: kCIInputRadiusKey)
            filter.setValue(params[.vignette], forKey: kCIInputIntensityKey)
            filter.setValue(0.6, forKey: "inputFalloff")
            result = filter.outputImage!
        }
        return extent.isInfinite ? result : result.cropped(to: extent)
    }

    private func cube(_ params: Params, _ analysis: Analysis, correction: Bool, tone: Bool, _ image: CIImage) -> CIImage {
        let transform = ColorTransform(params: params, analysis: analysis, includeCorrection: correction, includeTone: tone)
        guard !transform.isIdentity else { return image }
        return ColorCube.apply(transform, to: image)
    }

    /// Локальный контраст средних тонов (dehaze) без пересвета бликов: результат
    /// `CIUnsharpMask` с большим радиусом подмешивается по маске, которая гаснет в светах.
    private func localContrast(_ image: CIImage, amount: Double, radius: Double) -> CIImage {
        let extent = image.extent
        let sharpened = Self.unsharpMask(image, amount: amount, radius: radius).cropped(to: extent)
        let mask = ColorCube.apply(Self.highlightMaskTransform, to: image)
        let blend = CIFilter(name: "CIBlendWithMask")!
        blend.setValue(sharpened, forKey: kCIInputImageKey)
        blend.setValue(image, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: kCIInputMaskImageKey)
        return blend.outputImage!.cropped(to: extent)
    }

    /// Нерезкая маска с большим радиусом: `x + amount·(x − blur(x))`, как `CIUnsharpMask`, но размытие
    /// считается на копии, уменьшенной в `factor` раз (до 4×, σ после уменьшения ≥ 8 px). Гауссово размытие
    /// с σ в десятки пикселей на уменьшенной копии практически то же (разница ≤ 1/255), а на 4K-кадре
    /// видео это в разы быстрее (этап 2: превью и экспорт 4K упирались в размытие 77 px).
    static func unsharpMask(_ image: CIImage, amount: Double, radius: Double) -> CIImage {
        let factor = min(4, (radius / 8).rounded(.down))
        let extent = image.extent
        let clamped = image.clampedToExtent()
        let blurred: CIImage
        if factor >= 2, !extent.isInfinite {
            let small = clamped.transformed(by: CGAffineTransform(scaleX: 1 / factor, y: 1 / factor))
                .cropped(to: extent.applying(CGAffineTransform(scaleX: 1 / factor, y: 1 / factor)).insetBy(dx: -3 * radius / factor, dy: -3 * radius / factor))
            blurred = small.clampedToExtent().applyingGaussianBlur(sigma: radius / factor)
                .transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        } else {
            blurred = clamped.applyingGaussianBlur(sigma: radius)
        }
        // x·(1 + a) + blur·(−a). `CILinearDodgeBlendMode` при непрозрачных слоях — сумма без обрезки
        // (`CIAdditionCompositing` складывает и альфу, поэтому не подходит).
        func scaled(_ i: CIImage, _ k: Double) -> CIImage {
            i.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }
        return scaled(clamped, 1 + amount).applyingFilter("CILinearDodgeBlendMode", parameters: [
            kCIInputBackgroundImageKey: scaled(blurred, -amount),
        ]).cropped(to: extent)
    }

    /// Маска «не свет»: 1 в тенях и средних тонах, 0 в бликах (по максимуму канала).
    static let highlightMaskTransform: ColorTransform = {
        var t = ColorTransform()
        t.maskOnly = true
        return t
    }()
}
