import simd

/// Попиксельная часть пайплайна как функция цвета. Из неё строится 3D LUT (`ColorCube`).
///
/// Вход и выход — encoded Display P3 0…1 (так LUT равномернее покрывает тени), вся арифметика
/// внутри — в линейном P3, кроме кривых, которые по смыслу перцептивные (Contrast, Brightness,
/// Highlights/Shadows по светлоте, Hue).
///
/// Порядок шагов совпадает с `Pipeline.order`:
/// Color Correction → Exposure → Highlights → Shadows → Black Point → Contrast → Brightness →
/// Hue → Saturation. Между шагами значения не обрезаются (float), обрезка 0…1 только в конце.
struct ColorTransform: Hashable, Sendable {
    /// Black Point 1.0 соответствует уровню черного 0.05 в линейном P3 (≈ 63/255 в encoded):
    /// `x' = (x − 0.05·v) / (1 − 0.05·v)` по каналам.
    static let blackPointScale: Float = 0.05

    // Color Correction
    var correctionStrength: Float = 0
    var offset = SIMD3<Float>(repeating: 0)
    var redCompensation: Float = 0
    var blueCompensation: Float = 0
    var gains = SIMD3<Float>(repeating: 1)
    var midSaturation: Float = 0

    // Ручные инструменты
    var exposure: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var blackPoint: Float = 0
    var contrast: Float = 1
    var brightness: Float = 0
    var hue: Float = 0
    var saturation: Float = 1

    /// Служебный режим: вместо цвета — серая маска «не свет» для локального контраста.
    /// Используется только через `cubeValue` (без шейпера).
    var maskOnly = false

    init() {}

    /// - Parameters:
    ///   - includeCorrection: включить шаг Color Correction.
    ///   - includeTone: включить остальные цветовые инструменты.
    init(params: Params, analysis: Analysis, includeCorrection: Bool, includeTone: Bool) {
        if includeCorrection {
            correctionStrength = Float(params[.colorCorrection])
            offset = SIMD3<Float>(analysis.offset)
            redCompensation = Float(analysis.redCompensation)
            blueCompensation = Float(analysis.blueCompensation)
            gains = SIMD3<Float>(analysis.gains)
            midSaturation = Float(analysis.midSaturation)
        }
        if includeTone {
            exposure = Float(params[.exposure])
            highlights = Float(params[.highlights])
            shadows = Float(params[.shadows])
            blackPoint = Float(params[.blackPoint])
            contrast = Float(params[.contrast])
            brightness = Float(params[.brightness])
            hue = Float(params[.hue])
            saturation = Float(params[.saturation])
        }
    }

    var isIdentity: Bool {
        self == ColorTransform()
    }

    // MARK: - Вся функция

    /// Диапазон линейных значений после усилений, который покрывает LUT, по каналам:
    /// не меньше 2 и не меньше всего входного диапазона `[offset, 1]` после усиления —
    /// тогда оригинал восстанавливается без потерь (нужно для смешивания при CC < 1 и бликов).
    var shaperRange: SIMD3<Float> { simd_max(gains * (SIMD3(repeating: 1) - offset), SIMD3(repeating: 2)) }

    /// Нужен ли перед LUT шейпер (`CIColorMatrix`): только при шаге Color Correction.
    var usesShaper: Bool { correctionStrength > 0 }

    /// Шейпер: `(x − offset)·gains / shaperRange` по каналам, в линейном P3.
    /// Делается встроенным `CIColorMatrix` до LUT, поэтому сетка LUT покрывает значения уже после
    /// усилений: красный с усилением ×10 не сжимается в пару ячеек, и интерполяция не «ступенит».
    var shaperScale: SIMD3<Float> { gains / shaperRange }
    var shaperBias: SIMD3<Float> { -offset * gains / shaperRange }

    /// Эталон на CPU: то же, что шейпер + LUT на GPU (без интерполяции). encoded P3 → encoded P3.
    func apply(encoded input: SIMD3<Float>) -> SIMD3<Float> {
        guard usesShaper else { return cubeValue(input) }
        let shaped = ColorMath.decode(input) * shaperScale + shaperBias
        return cubeValue(ColorMath.encode(simd_clamp(shaped, SIMD3(repeating: 0), SIMD3(repeating: 1))))
    }

    /// Значение, которое хранится в узле LUT. Вход — encoded P3 (при шейпере — его выход).
    func cubeValue(_ input: SIMD3<Float>) -> SIMD3<Float> {
        if maskOnly {
            // Маска читается в линейном пространстве, поэтому значение кодируется.
            let m = 1 - ColorMath.smoothstep(0.75, 0.97, input.max())
            return SIMD3(repeating: ColorMath.encode(m))
        }
        var e = input
        if usesShaper {
            // Значения после вычета вуали и усилений; оригинал восстанавливается обратным ходом.
            // Пиксели темнее вуали (нижние 0.5 %) восстанавливаются как уровень вуали.
            let v = ColorMath.decode(input) * shaperRange
            let original = ColorMath.encode(v / gains + offset)
            let full = ColorMath.encode(Self.correct(gained: v, model: self))
            e = original + (full - original) * correctionStrength
        }
        e = tone(e)
        return simd_clamp(e, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    // MARK: - Color Correction (полный результат, линейный → линейный)

    /// Полная коррекция исходного линейного пикселя.
    static func correct(_ x: SIMD3<Float>, model m: ColorTransform) -> SIMD3<Float> {
        correct(gained: simd_max(x - m.offset, SIMD3(repeating: 0)) * m.gains, model: m)
    }

    /// Полная коррекция по значениям после вуали и усилений `v = (x − offset)·gains`.
    static func correct(gained input: SIMD3<Float>, model m: ColorTransform) -> SIMD3<Float> {
        let zero = SIMD3<Float>(repeating: 0)
        var v = input
        // Компенсация красного и синего (3C): `R̃' = R̃ + k·(1 − R̃)·G̃` до усилений,
        // здесь записана через значения после усилений. Множитель (1 − R̃) защищает от клиппинга:
        // уже красные объекты почти не получают добавки и не уходят в «алый».
        let g = v.y / m.gains.y
        v.x += m.gains.x * m.redCompensation * (1 - min(v.x / m.gains.x, 1)) * g
        v.z += m.gains.z * m.blueCompensation * (1 - min(v.z / m.gains.z, 1)) * g
        // Мягкое плечо: максимум канала выше 0.8 сжимается к 1, оттенок сохраняется.
        v = softClip(v)
        // Насыщенность средних тонов (dehaze по цвету, вибранс).
        if m.midSaturation > 0 {
            let y = ColorMath.luminance(v)
            let l = ColorMath.encode(y)
            let mid = ColorMath.smoothstep(0.1, 0.35, l) * (1 - ColorMath.smoothstep(0.65, 0.95, l))
            // Вибранс: слабо насыщенные цвета получают больше, уже насыщенные — меньше.
            let sat = v.max() > 1e-5 ? (v.max() - v.min()) / v.max() : 0
            v = simd_max(SIMD3(repeating: y) + (v - y) * (1 + m.midSaturation * mid * (1 - sat)), zero)
        }
        // Блики (солнце, поверхность) освещены светом, прошедшим меньше воды, и под водой
        // не бывают теплее белого. Если в светлых местах оригинала коррекция дала красный
        // перевес, цвет тянется к нейтральному — иначе солнце и блики становятся розовыми.
        let original = input / m.gains + m.offset
        let bright = ColorMath.smoothstep(0.6, 0.95, ColorMath.encode(ColorMath.luminance(original)))
        if bright > 0, v.x > max(v.y, v.z) {
            v += (SIMD3(repeating: v.max()) - v) * bright
        }
        // Защита кожи и песка.
        return protectWarmTones(v)
    }

    @inline(__always)
    static func softClip(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let knee: Float = 0.8
        let mx = v.max()
        guard mx > knee else { return v }
        let t = (mx - knee) / (1 - knee)
        let mapped = knee + (1 - knee) * (1 - exp(-t))
        return v * (mapped / mx)
    }

    /// Светлые тёплые тона (кожа, песок): насыщенность HSV выше 0.5 сжимается вдвое.
    /// Значение (max канала) и оттенок не меняются, поэтому кожа не темнеет и не уходит в оранжевый.
    @inline(__always)
    static func protectWarmTones(_ linear: SIMD3<Float>) -> SIMD3<Float> {
        let e = ColorMath.encode(simd_clamp(linear, SIMD3(repeating: 0), SIMD3(repeating: 1)))
        let w = ColorMath.warmToneWeight(encoded: e)
        guard w > 0 else { return linear }
        let mx = e.max()
        guard mx > 1e-4 else { return linear }
        let s = (mx - e.min()) / mx
        let knee: Float = 0.5
        guard s > knee else { return linear }
        let target = knee + (s - knee) * 0.5
        let newS = s + (target - s) * w
        let scaled = SIMD3(repeating: mx) - (SIMD3(repeating: mx) - e) * (newS / s)
        return ColorMath.decode(scaled)
    }

    // MARK: - Ручные инструменты (encoded → encoded)

    func tone(_ input: SIMD3<Float>) -> SIMD3<Float> {
        var e = input
        let zero = SIMD3<Float>(repeating: 0)

        if exposure != 0 || highlights != 0 || shadows != 0 || blackPoint != 0 {
            var lin = ColorMath.decode(e)
            // Exposure, EV.
            if exposure != 0 { lin *= exp2(exposure) }
            // Highlights / Shadows: кривая по светлоте, цвет масштабируется по яркости.
            if highlights != 0 || shadows != 0 {
                let y = ColorMath.luminance(lin)
                if y > 1e-6 {
                    var l = ColorMath.encode(y)
                    l = Self.highlightsCurve(l, amount: highlights)
                    l = Self.shadowsCurve(l, amount: shadows)
                    lin *= max(ColorMath.decode(l), 0) / y
                }
            }
            // Black Point: уровни по каналам.
            if blackPoint != 0 {
                let level = Self.blackPointScale * blackPoint
                lin = simd_max((lin - level) / (1 - level), zero)
            }
            e = ColorMath.encode(lin)
        }
        if contrast != 1 {
            e = SIMD3(Self.contrastCurve(e.x, contrast), Self.contrastCurve(e.y, contrast), Self.contrastCurve(e.z, contrast))
        }
        if brightness != 0 {
            let gamma = exp2(-brightness)
            let c = simd_clamp(e, zero, SIMD3(repeating: 1))
            e = SIMD3(pow(c.x, gamma), pow(c.y, gamma), pow(c.z, gamma))
        }
        if hue != 0 {
            e = ColorMath.hueRotation(degrees: hue) * e
        }
        if saturation != 1 {
            var lin = ColorMath.decode(e)
            let y = ColorMath.luminance(lin)
            var factor = saturation
            if saturation > 1.5 {
                // Защита кожи от «неонового» красного: выше 1.50 тёплые светлые тона почти не насыщаются.
                let w = ColorMath.warmToneWeight(encoded: simd_clamp(e, zero, SIMD3(repeating: 1)))
                factor = saturation - (saturation - 1.5) * w
            }
            lin = simd_max(SIMD3(repeating: y) + (lin - y) * factor, zero)
            e = ColorMath.encode(lin)
        }
        return e
    }

    /// Highlights: меняет только светлоту выше 0.5 (encoded). Монотонна при |amount| ≤ 1.
    @inline(__always)
    static func highlightsCurve(_ l: Float, amount h: Float) -> Float {
        guard h != 0 else { return l }
        let mask = ColorMath.smoothstep(0.5, 1, l)
        if h < 0 {
            return l * (1 + 0.25 * h * mask)
        }
        return l + 0.5 * h * mask * max(1 - l, 0)
    }

    /// Shadows: меняет только светлоту ниже 0.6 (encoded), черное остается черным.
    @inline(__always)
    static func shadowsCurve(_ l: Float, amount s: Float) -> Float {
        guard s != 0 else { return l }
        let u = min(max(l, 0) / 0.6, 1)
        return l + 0.6 * s * l * (1 - u) * (1 - u)
    }

    /// S-кривая вокруг средне-серого (18 % → 0.46 encoded). Наклон в опорной точке равен `k`,
    /// 0 и 1 неподвижны; k = 0 — весь кадр средне-серый.
    @inline(__always)
    static func contrastCurve(_ x: Float, _ k: Float) -> Float {
        let p: Float = 0.46
        let c = min(max(x, 0), 1)
        if c < p {
            return p * pow(c / p, k)
        }
        return 1 - (1 - p) * pow((1 - c) / (1 - p), k)
    }
}
