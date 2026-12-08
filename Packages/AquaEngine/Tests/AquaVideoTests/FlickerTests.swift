@preconcurrency import AVFoundation
import AquaVideo
import Foundation
import Testing

/// Мерцание на реальных роликах владельца (`samples/`, не в git: без них тест пропускается).
///
/// Метрика — `FlickerMetrics` (кадр уменьшен до 270 px по короткой стороне, средние линейные каналы):
/// - изменение результата между кадрами (среднее по ролику max_c |Δ ln|) не больше, чем у исходника,
///   × 1.25 + 0.002 (результат «растягивает» каналы, поэтому небольшой допуск);
/// - добавленное коррекцией (max_c |Δln r − Δln s|): p99 ≤ 0.01, т. е. коррекция сама по себе меняет
///   средние каналы меньше чем на 1 % между соседними кадрами.
/// Порог и факты — docs/plan.md, раздел 4.3.
struct FlickerTests {
    static let samples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples")

    static var available: Bool {
        FileManager.default.fileExists(atPath: samples.appendingPathComponent("GX010002.MP4").path)
    }

    @Test(.enabled(if: FlickerTests.available, "нет samples/GX010002.MP4"), arguments: ["GX010002.MP4"])
    func realVideoDoesNotFlicker(file: String) async throws {
        let asset = AVURLAsset(url: Self.samples.appendingPathComponent(file))
        let timeline = try await VideoAnalyzer().analyze(asset: asset)
        let state = VideoRenderState(timeline: timeline)
        let source = try await FlickerMetrics.channelMeans(asset: asset, state: state, mode: .original)
        let result = try await FlickerMetrics.channelMeans(asset: asset, state: state, mode: .result)
        let metrics = FlickerMetrics(times: source.times, source: source.means, result: result.means, sceneCuts: timeline.sceneCuts)
        print("мерцание \(file): \(metrics)")
        #expect(metrics.meanResultChange <= metrics.meanSourceChange * 1.25 + 0.002)
        #expect(metrics.p99AddedChange <= 0.01)
    }
}
