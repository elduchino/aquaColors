import AquaEngine
import Foundation

/// «Отпечаток» кадра для поиска смен сцены: гистограммы каналов (encoded, 16 корзин на канал).
public struct FrameSignature: Hashable, Sendable, Codable {
    public static let bins = 16
    /// 3 × `bins` долей, каждая тройка гистограмм нормирована на 1.
    public var histogram: [Float]

    public init(histogram: [Float]) { self.histogram = histogram }

    /// Отпечаток по пикселям BGRA8 (каждый `step`-й пиксель).
    public init(bgra: UnsafeRawBufferPointer, width: Int, height: Int, rowBytes: Int, step: Int = 3) {
        var h = [Float](repeating: 0, count: 3 * Self.bins)
        var count: Float = 0
        let p = bgra.bindMemory(to: UInt8.self)
        for y in stride(from: 0, to: height, by: step) {
            let row = y * rowBytes
            for x in stride(from: 0, to: width, by: step) {
                let i = row + x * 4
                h[Int(p[i + 2]) >> 4] += 1
                h[Self.bins + Int(p[i + 1]) >> 4] += 1
                h[2 * Self.bins + Int(p[i]) >> 4] += 1
                count += 1
            }
        }
        histogram = h.map { $0 / max(count, 1) }
    }

    /// Доля «переехавшей» массы гистограмм, средняя по каналам: 0 — одинаковые, 1 — без пересечения.
    public func distance(to other: FrameSignature) -> Float {
        guard histogram.count == other.histogram.count else { return 1 }
        var sum: Float = 0
        for i in histogram.indices { sum += abs(histogram[i] - other.histogram[i]) }
        return sum / 6
    }
}

/// Детектор резкой смены сцены по последовательным кадрам (работает потоком, во время чтения ролика).
///
/// Смена — скачок расстояния отпечатков между соседними кадрами: больше `absoluteThreshold`
/// и больше `relativeFactor ×` медианы последних расстояний (движение камеры даёт фоновый уровень).
/// Сцены короче `minimumSceneDuration` не заводятся (вспышка, рыба перед объективом).
public struct SceneCutDetector: Sendable {
    public var absoluteThreshold: Float = 0.25
    public var relativeFactor: Float = 4
    public var minimumSceneDuration = 0.5

    private var previous: FrameSignature?
    private var recent: [Float] = []
    private var lastCut = 0.0

    public init() {}

    /// Добавляет кадр; `true` — с этого кадра начинается новая сцена.
    public mutating func push(time: Double, signature: FrameSignature) -> Bool {
        defer { previous = signature }
        guard let previous else { return false }
        let d = signature.distance(to: previous)
        let median = recent.isEmpty ? 0 : recent.sorted()[recent.count / 2]
        recent.append(d)
        if recent.count > 15 { recent.removeFirst() }
        guard d > absoluteThreshold, d > relativeFactor * median + 0.02, time - lastCut >= minimumSceneDuration else {
            return false
        }
        lastCut = time
        // После смены фоновый уровень считается заново.
        recent = []
        return true
    }
}

/// Сборка `VideoTimeline` из ключевых кадров: сглаживание внутри сцен и общие `Params`.
public struct TimelineBuilder: Sendable {
    /// Ключевой кадр до сглаживания.
    public struct Sample: Sendable {
        public var time: Double
        public var result: MagicWandResult
        public var signature: FrameSignature

        public init(time: Double, result: MagicWandResult, signature: FrameSignature) {
            self.time = time
            self.result = result
            self.signature = signature
        }
    }

    /// Окно медианы (ключевых кадров) — убирает одиночные выбросы.
    public var medianWindow = 5
    /// σ гауссова сглаживания по времени, с. Больше — спокойнее, но медленнее отслеживание света.
    public var timeSigma = 1.5
    /// σ по расстоянию отпечатков: ключевые кадры с другим содержимым (поворот камеры) мешаются слабее.
    public var signatureSigma: Float = 0.2

    public init() {}

    public func build(samples: [Sample], sceneCuts: [Double], duration: Double) -> VideoTimeline {
        let samples = samples.sorted { $0.time < $1.time }
        let cuts = sceneCuts.sorted()
        func scene(_ t: Double) -> Int { cuts.reduce(0) { t + 1e-4 >= $1 ? $0 + 1 : $0 } }

        var keyframes: [VideoTimeline.Keyframe] = []
        let byScene = Dictionary(grouping: samples.indices, by: { scene(samples[$0].time) })
        for (sceneIndex, indices) in byScene {
            let group = indices.map { samples[$0] }
            let smoothed = smooth(group)
            for (sample, analysis) in zip(group, smoothed) {
                keyframes.append(.init(time: sample.time, scene: sceneIndex, analysis: analysis, raw: sample.result.analysis))
            }
        }
        return VideoTimeline(keyframes: keyframes, sceneCuts: cuts, params: Self.clipParams(samples.map(\.result.params)),
                             duration: duration)
    }

    /// Рекомендованные значения на весь ролик: медиана по ключевым кадрам каждого инструмента.
    static func clipParams(_ all: [Params]) -> Params {
        var params = Params()
        guard !all.isEmpty else { return params }
        for tool in Tool.allCases {
            let values = all.map { $0[tool] }.sorted()
            params[tool] = values[values.count / 2]
        }
        return params
    }

    /// Медиана по окну, затем двусторонний гауссов фильтр (время × отпечаток) с локальной линейной
    /// регрессией. Без сдвига во времени:
    /// ролик известен целиком, поэтому фильтр симметричный и смена света не запаздывает.
    func smooth(_ group: [Sample]) -> [Analysis] {
        let n = group.count
        guard n > 1 else { return group.map(\.result.analysis) }
        let raw = group.map { a -> [Double] in
            var c = a.result.analysis.components
            for i in Analysis.logComponents { c[i] = log(max(c[i], 1e-6)) }
            return c
        }
        let dims = raw[0].count
        let half = medianWindow / 2
        var medians = raw
        for k in 0..<n {
            // Окно симметричное и у краёв сужается: несимметричная медиана на тренде (плавная смена света)
            // запаздывала бы на краях сцены.
            let h = min(half, k, n - 1 - k)
            let lo = k - h, hi = k + h
            for d in 0..<dims {
                let window = (lo...hi).map { raw[$0][d] }.sorted()
                medians[k][d] = window[window.count / 2]
            }
        }
        var out: [Analysis] = []
        for k in 0..<n {
            // Взвешенная локальная линейная регрессия (значение в точке k): в отличие от среднего,
            // не тянет края сцены к середине и не запаздывает при плавной смене света.
            var sw = 0.0, st = 0.0, stt = 0.0
            var sv = [Double](repeating: 0, count: dims), stv = [Double](repeating: 0, count: dims)
            for j in 0..<n {
                let dt = group[j].time - group[k].time
                guard abs(dt) <= 3 * timeSigma else { continue }
                let ds = Double(group[j].signature.distance(to: group[k].signature) / signatureSigma)
                let w = exp(-dt * dt / (2 * timeSigma * timeSigma)) * exp(-ds * ds / 2)
                sw += w; st += w * dt; stt += w * dt * dt
                for d in 0..<dims {
                    sv[d] += w * medians[j][d]
                    stv[d] += w * dt * medians[j][d]
                }
            }
            let det = sw * stt - st * st
            // Мало точек или все в одно время — взвешенное среднее.
            let linear = det > 1e-9 * max(sw * stt, 1e-12)
            let c0 = (0..<dims).map { d in linear ? (stt * sv[d] - st * stv[d]) / det : sv[d] / sw }
            // Регрессия может чуть выйти за границы ряда: все поля, кроме усилений, неотрицательны.
            var c = c0.map { max($0, 0) }
            for i in Analysis.logComponents { c[i] = exp(c0[i]) }
            out.append(Analysis(components: c))
        }
        return out
    }
}
