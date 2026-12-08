@testable import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation
import Testing

/// Таймлайн анализа на синтетических последовательностях (15 кадров/с, ключевые кадры 3/с).
///
/// Пороги (docs/plan.md, раздел 4.3):
/// - ступенька «тропики → зелёная вода» даёт ровно одну смену сцены в пределах кадра от ступеньки,
///   модели сцен совпадают с анализом одного кадра (усиления ±3 %);
/// - шум внутри сцены (шум сенсора + мерцание яркости ±1.5 % на кадр): межкадровое изменение
///   усилений таймлайна ≤ 0.004 (ln) и разброс сглаженных усилений ≤ 50 % от разброса сырых;
/// - плавная смена света (тропики → глубина за 6 с): смен сцены нет, межкадровый шаг усилений
///   ≤ 0.02 (ln), модель на краях отслеживает анализ кадра (усиления ±6 %).
struct TimelineTests {
    static let fps = 15.0
    static let size = (w: 192, h: 128)

    static func frame(_ image: LinearImage, index: Int, noise: Double = 0.004, brightness: Double = 1) -> AnalysisFrame {
        var img = image
        if brightness != 1 { img.pixels = img.pixels.map { $0 * brightness } }
        return AnalysisFrame(time: Double(index) / fps, image: CIImage(cgImage: img.cgImage(noise: noise, seed: UInt64(index + 1))))
    }

    static func underwater(_ water: WaterType) -> LinearImage {
        water.apply(to: SyntheticScene.seabed(width: size.w, height: size.h))
    }

    /// Покадровые усиления таймлайна (ln).
    static func logGains(_ timeline: VideoTimeline, frames: Int) -> [SIMD3<Double>] {
        (0..<frames).map { i in
            let g = timeline.analysis(at: Double(i) / fps).gains
            return SIMD3(log(g.x), log(g.y), log(g.z))
        }
    }

    static func maxStep(_ series: [SIMD3<Double>], excluding cut: Int? = nil) -> Double {
        var m = 0.0
        for i in 1..<series.count where i != cut {
            let d = series[i] - series[i - 1]
            m = max(m, abs(d.x), abs(d.y), abs(d.z))
        }
        return m
    }

    static func std(_ v: [Double]) -> Double {
        let mean = v.reduce(0, +) / Double(v.count)
        return (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot()
    }

    @Test func stepGivesSceneCut() async throws {
        let a = Self.underwater(.tropical), b = Self.underwater(.green)
        let frames = (0..<90).map { Self.frame($0 < 45 ? a : b, index: $0) }
        let timeline = try await VideoAnalyzer().analyze(frames: ArrayFrameSequence(frames), duration: 6)
        print("ступенька: смены \(timeline.sceneCuts), ключевых кадров \(timeline.keyframes.count)")
        #expect(timeline.sceneCuts.count == 1)
        #expect(abs((timeline.sceneCuts.first ?? 0) - 3) <= 1 / Self.fps + 1e-6)

        let single = Analyzer().analyze(frames[10].image).analysis
        let single2 = Analyzer().analyze(frames[80].image).analysis
        for (t, ref) in [(1.0, single), (5.0, single2)] {
            let g = timeline.analysis(at: t).gains
            let ratio = g / ref.gains
            #expect(abs(ratio.x - 1) < 0.03 && abs(ratio.y - 1) < 0.03 && abs(ratio.z - 1) < 0.03, "t \(t): \(g) vs \(ref.gains)")
        }
        // Модель на кадре до смены — старая сцена, на кадре смены — новая (без смешивания).
        let before = timeline.analysis(at: 3 - 1 / Self.fps).gains, after = timeline.analysis(at: 3).gains
        #expect(abs(before.x / single.gains.x - 1) < 0.03)
        #expect(abs(after.x / single2.gains.x - 1) < 0.03)
    }

    @Test func noiseInsideSceneIsSmoothed() async throws {
        let a = Self.underwater(.tropical)
        var rng = SplitMix64(seed: 42)
        let frames = (0..<90).map { i in
            Self.frame(a, index: i, noise: 0.01, brightness: 1 + 0.015 * (2 * rng.nextUniform() - 1))
        }
        let timeline = try await VideoAnalyzer().analyze(frames: ArrayFrameSequence(frames), duration: 6)
        #expect(timeline.sceneCuts.isEmpty)
        let series = Self.logGains(timeline, frames: 90)
        let step = Self.maxStep(series)
        let rawStd = Self.std(timeline.keyframes.map { log($0.raw.gains.x) })
        let smoothStd = Self.std(timeline.keyframes.map { log($0.analysis.gains.x) })
        print(String(format: "шум: макс. шаг ln-усилений %.5f, разброс R сырой %.5f → сглаженный %.5f", step, rawStd, smoothStd))
        #expect(step <= 0.004)
        #expect(smoothStd <= 0.5 * rawStd + 1e-4)
    }

    @Test func gradualLightIsTracked() async throws {
        let a = Self.underwater(.tropical), b = Self.underwater(.deep)
        let n = 90
        let frames = (0..<n).map { i -> AnalysisFrame in
            let t = Double(i) / Double(n - 1)
            var img = a
            img.pixels = zip(a.pixels, b.pixels).map { $0 + ($1 - $0) * t }
            return Self.frame(img, index: i)
        }
        let timeline = try await VideoAnalyzer().analyze(frames: ArrayFrameSequence(frames), duration: Double(n) / Self.fps)
        #expect(timeline.sceneCuts.isEmpty, "смены: \(timeline.sceneCuts)")
        let series = Self.logGains(timeline, frames: n)
        let step = Self.maxStep(series)
        print(String(format: "плавный свет: макс. шаг ln-усилений %.4f; R %.3f → %.3f", step, exp(series[0].x), exp(series[n - 1].x)))
        #expect(step <= 0.02)
        for index in [3, n / 2, n - 4] {
            let ref = Analyzer().analyze(frames[index].image).analysis.gains
            let g = timeline.analysis(at: frames[index].time).gains
            let ratio = g / ref
            print(String(format: "плавный свет, кадр %d: таймлайн / анализ кадра = %.3f %.3f %.3f", index, ratio.x, ratio.y, ratio.z))
            #expect(abs(ratio.x - 1) < 0.06 && abs(ratio.y - 1) < 0.06 && abs(ratio.z - 1) < 0.06, "кадр \(index): \(g) vs \(ref)")
        }
    }

    @Test func clipParamsAreMedian() {
        var p1 = Params(), p2 = Params(), p3 = Params()
        p1[.colorCorrection] = 0.5; p2[.colorCorrection] = 0.9; p3[.colorCorrection] = 0.7
        p1[.sharpness] = 0.3; p2[.sharpness] = 0.4; p3[.sharpness] = 0.35
        let sample = { (p: Params, t: Double) in
            TimelineBuilder.Sample(time: t, result: MagicWandResult(analysis: .identity, params: p),
                                   signature: FrameSignature(histogram: [Float](repeating: 0, count: 48)))
        }
        let timeline = TimelineBuilder().build(samples: [sample(p1, 0), sample(p2, 1), sample(p3, 2)], sceneCuts: [], duration: 3)
        #expect(timeline.params[.colorCorrection] == 0.7)
        #expect(timeline.params[.sharpness] == 0.35)
    }
}
