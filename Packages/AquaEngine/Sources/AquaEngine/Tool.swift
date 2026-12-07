/// Ручные инструменты редактора.
///
/// Порядок кейсов — это порядок в ленте (D1 в docs/plan.md). Magic Wand стоит в ленте
/// перед ними, но своего значения не имеет: он вычисляет значения этих инструментов.
/// Порядок применения фильтров другой, см. `Pipeline.order`.
public enum Tool: String, CaseIterable, Sendable {
    case colorCorrection
    case saturation
    case hue
    case brightness
    case sharpness
    case contrast
    case exposure
    case highlights
    case shadows
    case blackPoint
    case vignette

    /// Допустимые значения (раздел 8 ТЗ). Hue — в градусах, Exposure — в EV.
    public var range: ClosedRange<Double> {
        switch self {
        case .colorCorrection, .blackPoint, .vignette: 0...1
        case .saturation, .sharpness, .contrast: 0...2
        case .hue: -180...180
        case .brightness, .highlights, .shadows: -1...1
        case .exposure: -2...2
        }
    }

    /// Нейтральное значение: инструмент не меняет кадр.
    ///
    /// Для Color Correction и Black Point в ТЗ указано «Авто»: это значение посчитает
    /// Magic Wand, а без него оно равно нейтральному.
    public var defaultValue: Double {
        switch self {
        case .saturation, .contrast: 1
        case .colorCorrection, .hue, .brightness, .sharpness, .exposure,
             .highlights, .shadows, .blackPoint, .vignette: 0
        }
    }
}
