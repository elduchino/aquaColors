import AquaEngine
import Foundation

/// Таймлайн анализа ролика: `[время → Analysis]` по сценам (раздел 3 ТЗ, «Видео: стабильность во времени»).
///
/// Ключевые кадры (≈ 3 в секунду и первый кадр каждой сцены) анализируются `Analyzer`, внутри сцены
/// ряд каждого поля `Analysis` сглаживается (медиана 5 → двусторонний гауссов фильтр, см. `TimelineBuilder`),
/// на каждый кадр значения интерполируются линейно между соседними ключевыми кадрами той же сцены.
/// На смене сцены интерполяции нет: до кадра смены — модель старой сцены, с него — новой.
///
/// Рекомендованные `Params` (Color Correction, Black Point, Sharpness, Shadows) одни на весь ролик —
/// медиана по ключевым кадрам: в MVP ручная правка действует на весь клип.
///
/// `Codable` — кэш анализа в приложении (повторно открытый ролик не анализируется заново).
public struct VideoTimeline: Hashable, Sendable, Codable {
    public struct Keyframe: Hashable, Sendable, Codable {
        /// Время кадра, с (время композиции, от начала ролика).
        public var time: Double
        /// Индекс сцены (0…).
        public var scene: Int
        /// Сглаженная модель — именно она идёт в рендер.
        public var analysis: Analysis
        /// Модель этого кадра до сглаживания (для отчётов и тестов).
        public var raw: Analysis

        public init(time: Double, scene: Int, analysis: Analysis, raw: Analysis) {
            self.time = time
            self.scene = scene
            self.analysis = analysis
            self.raw = raw
        }
    }

    /// Ключевые кадры по возрастанию времени.
    public var keyframes: [Keyframe]
    /// Времена смен сцены (первый кадр новой сцены), с. Сцена 0 начинается в 0.
    public var sceneCuts: [Double]
    /// Рекомендованные значения инструментов на весь ролик.
    public var params: Params
    /// Длительность ролика, с.
    public var duration: Double

    public init(keyframes: [Keyframe], sceneCuts: [Double], params: Params, duration: Double) {
        self.keyframes = keyframes.sorted { $0.time < $1.time }
        self.sceneCuts = sceneCuts.sorted()
        self.params = params
        self.duration = duration
    }

    /// Пустой таймлайн: Color Correction ничего не меняет.
    public static let identity = VideoTimeline(keyframes: [], sceneCuts: [], params: Params(), duration: 0)

    /// Одна модель на весь ролик (например, анализ одного кадра).
    public static func constant(_ result: MagicWandResult, duration: Double = 0) -> VideoTimeline {
        VideoTimeline(keyframes: [Keyframe(time: 0, scene: 0, analysis: result.analysis, raw: result.analysis)],
                      sceneCuts: [], params: result.params, duration: duration)
    }

    public var sceneCount: Int { sceneCuts.count + 1 }

    /// Сцена кадра во время `time`.
    public func scene(at time: Double) -> Int {
        // Небольшой допуск: время кадра из композиции может отличаться от записанного на доли миллисекунды.
        sceneCuts.reduce(0) { time + 1e-4 >= $1 ? $0 + 1 : $0 }
    }

    /// Две соседние модели и вес второй (0…1) для кадра во время `time`. Если кадр вне ключевых кадров
    /// своей сцены — одна модель с весом 0.
    public func bracket(at time: Double) -> (Analysis, Analysis, Double) {
        guard !keyframes.isEmpty else { return (.identity, .identity, 0) }
        let scene = scene(at: time)
        let inScene = keyframes.filter { $0.scene == scene }
        // Сцена без ключевого кадра (не бывает при анализе VideoAnalyzer) — ближайший по времени.
        guard let first = inScene.first, let last = inScene.last else {
            let nearest = keyframes.min { abs($0.time - time) < abs($1.time - time) }!
            return (nearest.analysis, nearest.analysis, 0)
        }
        if time <= first.time { return (first.analysis, first.analysis, 0) }
        if time >= last.time { return (last.analysis, last.analysis, 0) }
        let upper = inScene.firstIndex { $0.time > time }!
        let a = inScene[upper - 1], b = inScene[upper]
        let t = (time - a.time) / max(b.time - a.time, 1e-9)
        return (a.analysis, b.analysis, min(max(t, 0), 1))
    }

    /// Модель для кадра во время `time`: линейная интерполяция соседних ключевых кадров сцены.
    public func analysis(at time: Double) -> Analysis {
        let (a, b, t) = bracket(at: time)
        return t == 0 ? a : a.interpolated(to: b, t)
    }
}

extension Analysis {
    /// Покомпонентная линейная интерполяция всех числовых полей.
    public func interpolated(to other: Analysis, _ t: Double) -> Analysis {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { a + (b - a) * t }
        return Analysis(
            offset: mix(offset, other.offset),
            redCompensation: mix(redCompensation, other.redCompensation),
            blueCompensation: mix(blueCompensation, other.blueCompensation),
            gains: mix(gains, other.gains),
            midSaturation: mix(midSaturation, other.midSaturation),
            localContrast: mix(localContrast, other.localContrast),
            meanRGB: mix(meanRGB, other.meanRGB),
            cast: mix(cast, other.cast),
            haze: mix(haze, other.haze),
            waterFraction: mix(waterFraction, other.waterFraction),
            chromaSpread: mix(chromaSpread, other.chromaSpread))
    }

    /// Поля как вектор чисел (для сглаживания) и обратно.
    var components: [Double] {
        [offset.x, offset.y, offset.z, redCompensation, blueCompensation, gains.x, gains.y, gains.z,
         midSaturation, localContrast, meanRGB.x, meanRGB.y, meanRGB.z, cast, haze, waterFraction, chromaSpread]
    }

    init(components c: [Double]) {
        self.init(
            offset: SIMD3(c[0], c[1], c[2]), redCompensation: c[3], blueCompensation: c[4],
            gains: SIMD3(c[5], c[6], c[7]), midSaturation: c[8], localContrast: c[9],
            meanRGB: SIMD3(c[10], c[11], c[12]), cast: c[13], haze: c[14], waterFraction: c[15], chromaSpread: c[16])
    }

    /// Индексы полей, которые сглаживаются в логарифме (множители).
    static let logComponents: Set<Int> = [5, 6, 7]
}
