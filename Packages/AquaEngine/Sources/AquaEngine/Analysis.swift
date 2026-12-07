/// Модель коррекции одного кадра — результат анализа (Magic Wand).
///
/// В отличие от `Params` (значения ползунков), `Analysis` описывает сам кадр: что нужно
/// сделать, чтобы получить «полную коррекцию» (Color Correction = 1). Ползунок Color Correction
/// смешивает оригинал и этот результат. `Analysis` хранится вместе с сессией файла; пресеты
/// хранят только `Params`, поэтому один пресет даёт на каждом кадре свою коррекцию.
///
/// Все числа — в линейном Display P3 (см. `ColorMath`), 0…1. Полная коррекция пикселя (`ColorTransform.correct`):
/// 1. вычесть `offset` (обратное рассеяние, «вуаль») по каналам;
/// 2. компенсация красного и синего по зелёному (3C, Ancuti):
///    `R' = R + redCompensation·(1 − R)·G`, `B' = B + blueCompensation·(1 − B)·G`;
/// 3. умножить на `gains` (баланс белого и растяжка каналов вместе);
/// 4. мягкое плечо в светах (без жёсткого клиппинга, оттенок сохраняется);
/// 5. подъём насыщенности в средних тонах на `midSaturation`;
/// 6. блики: в светлых местах оригинала красный перевес убирается (солнце не розовеет);
/// 7. защита кожи и песка (насыщенность светлых тёплых тонов ограничивается).
/// Пространственный шаг — локальный контраст (dehaze) силой `localContrast`.
public struct Analysis: Hashable, Sendable, Codable {
    /// Вычитается из каждого канала до остальных шагов.
    public var offset: SIMD3<Double>
    /// `α·(Ḡ − R̄)` из формулы 3C; 0 — без компенсации.
    public var redCompensation: Double
    /// То же для синего (зелёная вода, где синий ослаблен сильнее зелёного).
    public var blueCompensation: Double
    /// Усиления каналов после компенсации.
    public var gains: SIMD3<Double>
    /// Добавка к насыщенности средних тонов (0 — нет).
    public var midSaturation: Double
    /// Сила локального контраста при Color Correction = 1 (интенсивность `CIUnsharpMask`).
    public var localContrast: Double

    // Диагностика: не влияет на рендер, показывается в engine-bench.

    /// Средние каналы исходного кадра (линейные).
    public var meanRGB: SIMD3<Double>
    /// Сила каста: максимальное отклонение средних каналов от их среднего, 0 — нейтрально.
    public var cast: Double
    /// Оценка мутности 0…1.
    public var haze: Double
    /// Доля кадра, занятая «водой» (пиксели, близкие к доминирующему цвету), 0…1.
    public var waterFraction: Double
    /// Разброс хроматичностей кадра; меньше 0.09 — «мало цветовой информации».
    public var chromaSpread: Double

    public init(
        offset: SIMD3<Double> = .zero,
        redCompensation: Double = 0,
        blueCompensation: Double = 0,
        gains: SIMD3<Double> = .one,
        midSaturation: Double = 0,
        localContrast: Double = 0,
        meanRGB: SIMD3<Double> = .zero,
        cast: Double = 0,
        haze: Double = 0,
        waterFraction: Double = 0,
        chromaSpread: Double = 0
    ) {
        self.offset = offset
        self.redCompensation = redCompensation
        self.blueCompensation = blueCompensation
        self.gains = gains
        self.midSaturation = midSaturation
        self.localContrast = localContrast
        self.meanRGB = meanRGB
        self.cast = cast
        self.haze = haze
        self.waterFraction = waterFraction
        self.chromaSpread = chromaSpread
    }

    /// Ничего не меняет: полная коррекция равна оригиналу.
    public static let identity = Analysis()
}

/// Результат Magic Wand: модель кадра и рекомендованные значения инструментов
/// (Color Correction, Black Point, Sharpness; остальные нейтральны).
public struct MagicWandResult: Hashable, Sendable {
    public var analysis: Analysis
    public var params: Params
}
