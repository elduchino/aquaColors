import Foundation

/// Авто-1080p (ТЗ, разд. 7: «при нехватке мощности превью автоматически снижается до 1080p с пометкой»).
///
/// Превью стартует в полном размере. За первые `window` секунд воспроизведения (после `warmup` — первые кадры
/// строят LUT и компилируют ядра) считаются показанные кадры и время каждого. Если пропущено больше
/// `maxDropRatio` кадров или p90 времени кадра выше длительности кадра — превью до конца сессии идёт
/// в `.preview(maxShortSide: 1080)`. Решение принимается один раз. Считается только воспроизведение
/// после анализа (во время анализа процессор занят им).
struct PreviewQualityMonitor: Equatable {
    enum Decision: Equatable {
        case undecided
        case keepFull
        case reduce
    }

    /// Длительность кадра ролика, с (1 / nominalFrameRate).
    let frameDuration: Double
    var window = 2.0
    var warmup = 0.5
    var maxDropRatio = 0.10

    private(set) var decision: Decision = .undecided
    private(set) var warmedUp = 0.0
    private(set) var measuredSeconds = 0.0
    private(set) var frames = 0
    private(set) var frameSeconds: [Double] = []

    init(frameDuration: Double) {
        self.frameDuration = frameDuration > 0 ? frameDuration : 1.0 / 30
    }

    /// Кусок воспроизведения: сколько секунд шло воспроизведение, сколько кадров показано за это время
    /// и время построения / рендера каждого из них.
    mutating func record(playedSeconds: Double, frames count: Int, frameSeconds times: [Double]) {
        guard decision == .undecided, playedSeconds > 0 else { return }
        if warmedUp < warmup {
            warmedUp += playedSeconds
            return
        }
        measuredSeconds += playedSeconds
        frames += count
        frameSeconds += times
        if measuredSeconds >= window { decision = evaluate() }
    }

    /// Доля пропущенных кадров за измеренное время (0…1).
    var dropRatio: Double {
        let expected = measuredSeconds / frameDuration
        guard expected > 0 else { return 0 }
        return min(max(1 - Double(frames) / expected, 0), 1)
    }

    /// p90 времени кадра, с.
    var p90FrameSeconds: Double {
        guard !frameSeconds.isEmpty else { return 0 }
        let sorted = frameSeconds.sorted()
        return sorted[min(Int((Double(sorted.count) * 0.9).rounded(.up)) - 1, sorted.count - 1)]
    }

    private func evaluate() -> Decision {
        dropRatio > maxDropRatio || p90FrameSeconds > frameDuration ? .reduce : .keepFull
    }
}
