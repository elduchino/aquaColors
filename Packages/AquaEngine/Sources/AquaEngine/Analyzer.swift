import CoreImage
import Foundation
import simd

/// Анализ кадра и Magic Wand v1 (раздел 3 ТЗ).
///
/// Кадр всегда уменьшается до `analysisLongSide` по длинной стороне, статистика считается
/// в линейном Display P3 (см. `ColorMath`). Поэтому превью, экспорт и кадр видео дают одну и ту же модель.
///
/// Порядок шагов (выбран ради качества, отличается от таблицы ТЗ — красный раньше баланса,
/// как у Ancuti):
/// 1. Статистика: средние, перцентили 0.5 % и 99.5 % по каналам, доля «воды», разброс
///    хроматичностей, мутность. «Мало цветовой информации» (вода ≥ 70 % или разброс < 0.09)
///    делает коррекцию осторожнее (см. шаги 4 и 8).
/// 2. Вуаль: из каждого канала вычитается его нижний перцентиль 0.5 % (не больше 80 % среднего) (обратное рассеяние).
/// 3. Компенсация красного (и синего в зелёной воде) по 3C — ровно настолько, чтобы
///    усиление канала относительно зелёного не превышало `maxChannelRatio`.
/// 4. Баланс белого: среднее геометрическое gray-world и white-patch (перцентиль 99 %),
///    оба со сниженным весом «воды»; ограничение отношения усилений (жёстче, если кадр —
///    почти одна вода); часть каста сохраняется пропорционально доле воды (вода остаётся голубой).
/// 5. Растяжка: перцентиль 99.5 % максимума каналов → 0.92, мягкое плечо в светах.
///    Ограничитель: в доминирующем цвете воды после коррекции красный ≤ 0.8 × зелёного
///    (синяя вода) или ≤ 1.1 × зелёного (зелёная) — вода не уходит в сиреневый и пурпур;
///    и по всему кадру: сиреневых/фиолетовых пикселей после коррекции не больше 20 %.
/// 6. Dehaze: локальный контраст и насыщенность средних тонов по оценке мутности.
/// 7. Защита кожи и песка и нейтральные пересветы — внутри `ColorTransform.correct`.
/// 8. Рекомендации: Color Correction (меньше 1 при слабом касте и при малой цветовой информации),
///    Black Point (по остаточной вуали после коррекции), Sharpness 0.30–0.40 по мутности,
///    Shadows при тёмной медиане.
public struct Analyzer: Sendable {
    public static let analysisLongSide = 512

    /// Максимальное отношение усиления красного (синего) к зелёному без компенсации.
    static let maxChannelRatio: Float = 2.5
    /// Жёсткий предел отношения усилений каналов.
    static let hardChannelRatio: Float = 5
    /// Тёплая цель баланса белого: множители R, G, B после баланса.
    static let warmTarget = SIMD3<Float>(1.05, 1, 0.96)

    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
        .cacheIntermediates: false,
    ])

    public init() {}

    public func analyze(_ image: CIImage) -> MagicWandResult {
        let (pixels, width) = Self.analysisPixelsWithWidth(of: image)
        return analyze(pixels: pixels, width: width)
    }

    /// Уменьшенная копия кадра как массив линейных RGB (Display P3, обрезка 0…1), строки сверху вниз.
    static func analysisPixels(of image: CIImage) -> [SIMD3<Float>] {
        analysisPixelsWithWidth(of: image).0
    }

    static func analysisPixelsWithWidth(of image: CIImage) -> ([SIMD3<Float>], Int) {
        var input = image
        let extent = input.extent
        input = input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let longSide = max(extent.width, extent.height)
        var rect = CGRect(origin: .zero, size: extent.size)
        if longSide > CGFloat(analysisLongSide) {
            let scale = CGFloat(analysisLongSide) / longSide
            let filter = CIFilter(name: "CILanczosScaleTransform")!
            filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(scale, forKey: kCIInputScaleKey)
            filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
            input = filter.outputImage!
            rect = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
        }
        let width = max(Int(rect.width), 1), height = max(Int(rect.height), 1)
        var buffer = [Float](repeating: 0, count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            context.render(
                input, toBitmap: raw.baseAddress!, rowBytes: width * 16,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf,
                colorSpace: ColorMath.linearSpace)
        }
        var pixels = [SIMD3<Float>]()
        pixels.reserveCapacity(width * height)
        let one = SIMD3<Float>(repeating: 1), zero = SIMD3<Float>(repeating: 0)
        for i in 0..<(width * height) {
            let p = SIMD3(buffer[i * 4], buffer[i * 4 + 1], buffer[i * 4 + 2])
            pixels.append(simd_clamp(p, zero, one))
        }
        return (pixels, width)
    }

    // MARK: - Ядро анализа

    /// - Parameter width: ширина кадра в пикселях (строки сверху вниз); нужна для поиска
    ///   открытой воды в верхней части кадра. `nil` — без этой проверки.
    func analyze(pixels: [SIMD3<Float>], width: Int? = nil) -> MagicWandResult {
        guard !pixels.isEmpty else { return MagicWandResult(analysis: .identity, params: Params()) }
        let n = Float(pixels.count)
        let zero = SIMD3<Float>(repeating: 0)

        // 1. Статистика.
        let mean = pixels.reduce(zero, +) / n
        let low = Self.percentiles(pixels, 0.005)
        let water = Self.waterness(pixels)
        let waterFraction = water.reduce(0, +) / n
        let cast = Self.cast(mean)
        let haze = Self.haze(pixels)

        // 2. Вуаль.
        let offset = simd_min(low, mean * 0.8)
        var shifted = pixels.map { simd_max($0 - offset, zero) }

        // Вес пикселя для баланса белого: вода весит меньше, иначе кадр «почти одна вода»
        // целиком уходит в серый и пурпур, а white-patch берётся с бликов воды.
        let weights: [Float] = water.map { 1 - 0.85 * $0 }
        // «Мало цветовой информации»: кадр почти одна вода или всё в нём одного водного цвета
        // (силуэты, красного нет вовсе). Тогда коррекция осторожнее: часть каста сохраняется,
        // сила по умолчанию ниже, предел усилений жёстче.
        let spread = Self.chromaSpread(pixels)
        let wd = max(ColorMath.smoothstep(0.7, 0.95, waterFraction), 1 - ColorMath.smoothstep(0.065, 0.09, spread))

        // 3. Компенсация по 3C.
        var ratios = Self.channelGains(shifted, weights: weights)
        let m = Self.weightedMean(shifted, weights)
        let redComp = Self.compensation(channel: 0, ratio: ratios.x / ratios.y, pixels: shifted, weights: weights, mean: m)
        let blueComp = Self.compensation(channel: 2, ratio: ratios.z / ratios.y, pixels: shifted, weights: weights, mean: m)
        if redComp > 0 || blueComp > 0 {
            shifted = shifted.map { v in
                var c = v
                c.x += redComp * (1 - min(c.x, 1)) * c.y
                c.z += blueComp * (1 - min(c.z, 1)) * c.y
                return c
            }
            ratios = Self.channelGains(shifted, weights: weights)
        }

        // 4. Баланс белого с ограничениями.
        var w = ratios / ratios.y
        let hardRatio = Self.hardChannelRatio - 2 * wd
        w = simd_clamp(w, SIMD3(repeating: 1 / hardRatio), SIMD3(repeating: hardRatio))
        // «Мало цветовой информации»: часть каста сохраняется (только цвет — тон и dehaze
        // остаются полными), вода остаётся голубой, а не серой.
        let retention = 0.3 * wd
        w = SIMD3(pow(w.x, 1 - retention), 1, pow(w.z, 1 - retention))
        // Цель баланса — не строгий серый, а чуть тёплый: так подводная сцена воспринимается
        // естественнее (оценка владельца, итерация 1). Кожу и песок держит защита тёплых тонов.
        // Кадры почти без красного (iPhone на глубине, красный ≈ 0 до коррекции): после баланса
        // кожа и песок остаются серо-голубыми, поэтому цель ещё теплее.
        let redDeficit = 1 - ColorMath.smoothstep(0.05, 0.25, mean.x / max(mean.y, 1e-4))
        w *= Self.warmTarget + SIMD3(0.06, 0, -0.02) * redDeficit
        // Яркость среднего не меняется балансом белого.
        let meanShifted = Self.weightedMean(shifted, weights)
        w *= ColorMath.luminance(meanShifted) / max(ColorMath.luminance(meanShifted * w), 1e-6)

        // 5. Растяжка по 99.5 % максимума каналов.
        let peaks = Self.percentile(shifted.map { ($0 * w).max() }, 0.995)
        let stretch = min(max(0.92 / max(peaks, 1e-4), 0.7), 4)
        var gains = w * stretch

        // Вода не должна стать розовой, пурпурной или сиреневой: в доминирующем цвете воды после
        // коррекции красный не выше 0.8 × зелёного (в синей воде) или 1.1 × зелёного (в зелёной,
        // где синий слабее). Иначе усиление красного уменьшается. Вода остаётся синей или бирюзовой.
        if let width, let waterColor = Self.openWaterColor(pixels, width: width) {
            let limit: Float = waterColor.z >= waterColor.y ? 0.8 : 1.1
            for _ in 0..<3 {
                var probe = ColorTransform()
                probe.offset = offset
                probe.redCompensation = redComp
                probe.blueCompensation = blueComp
                probe.gains = gains
                let corrected = ColorTransform.correct(waterColor, model: probe)
                guard corrected.x > corrected.y * limit, corrected.x > 1e-5 else { break }
                gains.x *= corrected.y * limit / corrected.x
            }
        }

        // Сиреневые и фиолетовые области на большой площади под водой неестественны: это
        // перекорректированная синяя вода. Если после коррекции таких пикселей больше 20 %
        // (оттенок HSV 220–300° — с запасом: R ≈ G < B и пурпур; насыщенность 0.12–0.5, не тёмные; естественная синяя вода — 200–220°), усиление красного уменьшается.
        // Фиолетовые объекты (кораллы; на ColorChecker ≈ 14 %) обычно занимают меньше.
        for _ in 0..<8 {
            var probe = ColorTransform()
            probe.offset = offset
            probe.redCompensation = redComp
            probe.blueCompensation = blueComp
            probe.gains = gains
            guard Self.lavenderFraction(pixels, model: probe) > 0.2 else { break }
            gains.x *= 0.9
        }

        // 6. Dehaze.
        let localContrast = min(0.22 + 0.8 * haze, 0.45)
        // Вибранс средних тонов: сильнее в мутных кадрах и при малой цветовой информации
        // («хочется больше цветов»).
        let midSaturation = 0.2 + 0.2 * haze + 0.15 * wd

        let analysis = Analysis(
            offset: SIMD3<Double>(offset),
            redCompensation: Double(redComp),
            blueCompensation: Double(blueComp),
            gains: SIMD3<Double>(gains),
            midSaturation: Double(midSaturation),
            localContrast: Double(localContrast),
            meanRGB: SIMD3<Double>(mean),
            cast: Double(cast),
            haze: Double(haze),
            waterFraction: Double(waterFraction),
            chromaSpread: Double(spread)
        )

        // 8. Рекомендованные значения инструментов.
        var params = Params()
        var strength = min(max(0.5 + 1.5 * cast, 0.5), 1)
        // Осторожность при малой цветовой информации — в основном через сохранение каста
        // (шаг 4); сила снижается немного, чтобы тон и dehaze оставались заметными.
        strength -= 0.3 * wd
        params[.colorCorrection] = Double(strength)

        var transform = ColorTransform(params: params, analysis: analysis, includeCorrection: true, includeTone: false)
        transform.correctionStrength = Float(params[.colorCorrection])
        let corrected = pixels.map { ColorMath.luminance(ColorMath.decode(transform.apply(encoded: ColorMath.encode($0)))) }
        // Black Point снимает 60 % остаточной вуали (перцентиль 0.5 % яркости после коррекции),
        // не больше 0.4. Множитель меньше 1 — ради устойчивости: перцентиль тёмных шумит.
        let residualBlack = Self.percentile(corrected, 0.005)
        params[.blackPoint] = Double(min(max(0.6 * residualBlack / ColorTransform.blackPointScale, 0), 0.4))
        // Резкость против мутности: 0.30–0.40 (верх диапазона ТЗ 0.20–0.40).
        params[.sharpness] = Double(0.3 + 0.1 * min(haze / 0.15, 1))
        // Тёмные средние тона после коррекции (тёмная кожа, тень под рифом) — подъём Shadows.
        let medianLightness = ColorMath.encode(Self.percentile(corrected, 0.5))
        params[.shadows] = Double(min(max((0.42 - medianLightness) * 1.5, 0), 0.3))

        return MagicWandResult(analysis: analysis, params: params)
    }

    // MARK: - Помощники

    /// Усиления каналов (до нормировки): среднее геометрическое gray-world и white-patch.
    static func channelGains(_ pixels: [SIMD3<Float>], weights: [Float]) -> SIMD3<Float> {
        let m = simd_max(weightedMean(pixels, weights), SIMD3(repeating: 1e-4))
        let p = simd_max(SIMD3(
            percentile(pixels.map(\.x), 0.99, weights: weights),
            percentile(pixels.map(\.y), 0.99, weights: weights),
            percentile(pixels.map(\.z), 0.99, weights: weights)), SIMD3(repeating: 1e-4))
        let grayWorld = SIMD3<Float>(repeating: (m.x + m.y + m.z) / 3) / m
        let whitePatch = SIMD3<Float>(repeating: (p.x + p.y + p.z) / 3) / p
        return (grayWorld * whitePatch).squareRoot()
    }

    /// Коэффициент 3C `α·(Ḡ − C̄)`: добавка канала по зелёному, нужная, чтобы отношение
    /// усилений `ratio` упало до `maxChannelRatio`. α ограничен 0…1.
    static func compensation(channel: Int, ratio: Float, pixels: [SIMD3<Float>], weights: [Float], mean: SIMD3<Float>) -> Float {
        guard ratio > maxChannelRatio, mean.y > mean[channel] else { return 0 }
        let target = mean[channel] * ratio / maxChannelRatio
        var sum: Float = 0, total: Float = 0
        for (p, w) in zip(pixels, weights) {
            sum += w * (1 - min(p[channel], 1)) * p.y
            total += w
        }
        let perUnit = (mean.y - mean[channel]) * sum / max(total, 1e-6)
        guard perUnit > 1e-6 else { return 0 }
        let alpha = min(max((target - mean[channel]) / perUnit, 0), 1)
        return alpha * (mean.y - mean[channel])
    }

    static func weightedMean(_ pixels: [SIMD3<Float>], _ weights: [Float]) -> SIMD3<Float> {
        var sum = SIMD3<Float>(repeating: 0)
        var total: Float = 0
        for (p, w) in zip(pixels, weights) {
            sum += p * w
            total += w
        }
        return sum / max(total, 1e-6)
    }

    /// Отклонение средних каналов от серого: 0 — нейтрально, ~0.7 — сильный подводный каст.
    static func cast(_ mean: SIMD3<Float>) -> Float {
        let avg = (mean.x + mean.y + mean.z) / 3
        guard avg > 1e-5 else { return 0 }
        return simd_reduce_max(simd_abs(mean / avg - 1))
    }

    /// Мутность: насколько подняты тени в зелёном и синем (красный под водой тёмный
    /// и без вуали, поэтому в «тёмный канал» не входит).
    static func haze(_ pixels: [SIMD3<Float>]) -> Float {
        let darkGB = percentile(pixels.map { min($0.y, $0.z) }, 0.01)
        let brightGB = percentile(pixels.map { max($0.y, $0.z) }, 0.5)
        guard brightGB > 1e-4 else { return 0 }
        return min(max(darkGB / brightGB, 0), 1)
    }

    /// «Водность» пикселя 0…1: хроматичность `rgb/(r+g+b)` близка к медианной, а медиана —
    /// «водная» (красного заметно меньше трети). Плавный порог, чтобы шум не дёргал долю воды.
    static func waterness(_ pixels: [SIMD3<Float>]) -> [Float] {
        let chroma = chromaticities(pixels)
        let median = SIMD3(
            percentile(chroma.map(\.x), 0.5),
            percentile(chroma.map(\.y), 0.5),
            percentile(chroma.map(\.z), 0.5))
        guard median.x < 0.25 else { return [Float](repeating: 0, count: pixels.count) }
        return chroma.map { 1 - ColorMath.smoothstep(0.04, 0.09, simd_length($0 - median)) }
    }

    /// Разброс хроматичностей (длина вектора СКО r, g, b) по не слишком тёмным пикселям.
    /// Подводные кадры с содержимым: 0.10–0.16; вода и силуэты: 0.06–0.07.
    static func chromaSpread(_ pixels: [SIMD3<Float>]) -> Float {
        let chroma = chromaticities(pixels)
        let weights = pixels.map { ColorMath.smoothstep(0.005, 0.02, ColorMath.luminance($0)) }
        let mean = weightedMean(chroma, weights)
        var variance = SIMD3<Float>(repeating: 0)
        var total: Float = 0
        for (c, w) in zip(chroma, weights) {
            let d = c - mean
            variance += d * d * w
            total += w
        }
        guard total > 0 else { return 0 }
        variance /= total
        return (variance.x + variance.y + variance.z).squareRoot()
    }

    /// Цвет открытой воды: средний цвет верхней четверти кадра, если она плавная
    /// (резких цветовых границ < 3 %), сине-зелёная (красного < 25 %) и не тёмная
    /// (светлота encoded ≥ 0.2). Под водой открытая вода — сверху; при съёмке вниз, тёмном
    /// фоне и пёстром верхе кадра — `nil`.
    static func openWaterColor(_ pixels: [SIMD3<Float>], width: Int) -> SIMD3<Float>? {
        let rows = pixels.count / max(width, 1)
        let top = Array(pixels.prefix(max(rows / 4, 1) * width))
        guard !top.isEmpty, edgeFraction(top, width: width) < 0.03 else { return nil }
        let color = top.reduce(SIMD3<Float>(repeating: 0), +) / Float(top.count)
        let total = color.x + color.y + color.z
        guard total > 0, color.x / total < 0.25, ColorMath.encode(ColorMath.luminance(color)) >= 0.2 else { return nil }
        return color
    }

    /// Доля резких границ: соседние (вправо и вниз) пиксели с разницей хроматичностей > 0.03.
    /// Открытая вода — плавный градиент (почти 0), пёстрые объекты и мишени — заметно больше.
    static func edgeFraction(_ pixels: [SIMD3<Float>], width: Int) -> Float {
        let chroma = chromaticities(pixels)
        let rows = pixels.count / max(width, 1)
        guard rows > 1, width > 1 else { return 0 }
        var edges = 0, total = 0
        for y in 0..<(rows - 1) {
            for x in 0..<(width - 1) {
                let i = y * width + x
                // Совсем тёмные пиксели (шум) не считаются.
                guard pixels[i].y + pixels[i].z > 0.02 else { continue }
                total += 1
                if simd_length(chroma[i] - chroma[i + 1]) > 0.03 || simd_length(chroma[i] - chroma[i + width]) > 0.03 {
                    edges += 1
                }
            }
        }
        return total > 0 ? Float(edges) / Float(total) : 0
    }

    /// Доля пикселей (каждый 4-й), которые после полной коррекции сиреневые или фиолетовые.
    static func lavenderFraction(_ pixels: [SIMD3<Float>], model: ColorTransform) -> Float {
        var count = 0, total = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let e = ColorMath.encode(simd_clamp(ColorTransform.correct(pixels[i], model: model), SIMD3(repeating: 0), SIMD3(repeating: 1)))
            total += 1
            let mx = e.max()
            guard mx > 0.3 else { continue }
            let sat = (mx - e.min()) / mx
            let hue = ColorMath.hue(e)
            if sat > 0.12, sat < 0.5, hue > 220, hue < 300 { count += 1 }
        }
        return total > 0 ? Float(count) / Float(total) : 0
    }

    static func chromaticities(_ pixels: [SIMD3<Float>]) -> [SIMD3<Float>] {
        pixels.map { p in
            let s = p.x + p.y + p.z
            return s > 1e-3 ? p / s : SIMD3(repeating: 1.0 / 3)
        }
    }

    static func percentiles(_ pixels: [SIMD3<Float>], _ q: Float) -> SIMD3<Float> {
        SIMD3(
            percentile(pixels.map(\.x), q),
            percentile(pixels.map(\.y), q),
            percentile(pixels.map(\.z), q))
    }

    /// Перцентиль по гистограмме в 4096 корзин на 0…1 (с весами пикселей, если они заданы).
    static func percentile(_ values: [Float], _ q: Float, weights: [Float]? = nil) -> Float {
        guard !values.isEmpty else { return 0 }
        let bins = 4096
        var histogram = [Float](repeating: 0, count: bins)
        var total: Float = 0
        for (k, v) in values.enumerated() {
            let i = Int((min(max(v, 0), 1) * Float(bins - 1)).rounded())
            let w = weights?[k] ?? 1
            histogram[i] += w
            total += w
        }
        let target = total * q
        var cumulative: Float = 0
        for (i, count) in histogram.enumerated() {
            cumulative += count
            if cumulative > target { return Float(i) / Float(bins - 1) }
        }
        return 1
    }
}
