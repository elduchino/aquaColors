@preconcurrency import AVFoundation
@testable import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation
import Testing

/// То, что нужно редактору видео S09 (этап 4): кэш анализа (`VideoTimeline: Codable`), отмена анализа,
/// счётчик кадров превью для авто-1080p.
@Suite(.serialized)
struct EditorSupportTests {
    @Test func timelineCodableRoundTrip() async throws {
        let a = TimelineTests.underwater(.tropical), b = TimelineTests.underwater(.green)
        let frames = (0..<60).map { TimelineTests.frame($0 < 30 ? a : b, index: $0) }
        let timeline = try await VideoAnalyzer().analyze(frames: ArrayFrameSequence(frames), duration: 4)
        #expect(timeline.keyframes.count > 5)
        #expect(timeline.sceneCuts.count == 1)
        let data = try JSONEncoder().encode(timeline)
        let decoded = try JSONDecoder().decode(VideoTimeline.self, from: data)
        #expect(decoded == timeline)
        // Модель кадра после декодирования — та же.
        for t in stride(from: 0.0, through: 4, by: 0.37) {
            #expect(decoded.analysis(at: t) == timeline.analysis(at: t))
        }
        print("таймлайн 4 с, \(timeline.keyframes.count) ключевых кадров: JSON \(data.count) байт")
    }

    @Test func analysisCancelsPromptly() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "cancel-analysis", seconds: 12, audio: false))
        let progressSeen = ProgressBox()
        let task = Task {
            try await VideoAnalyzer().analyze(asset: asset) { progressSeen.set($0) }
        }
        // Дождаться начала чтения, затем отменить.
        while progressSeen.value <= 0 { try await Task.sleep(for: .milliseconds(5)) }
        let cancelled = ProcessInfo.processInfo.systemUptime
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("анализ не отменился")
        } catch is CancellationError {
        }
        let seconds = ProcessInfo.processInfo.systemUptime - cancelled
        print(String(format: "отмена анализа: %.3f с, прогресс %.2f", seconds, progressSeen.value))
        // Полный анализ этого ролика под нагрузкой идёт десятки секунд; отмена ждёт только кадр в чтении
        // и уже начатые `Analyzer` ключевых кадров. Отдельно — 0.1–0.3 с; при параллельных наборах тестов
        // (все ядра заняты) бывало 1.4–2.3 с, отсюда запас. Экран редактора закрывается сразу, не дожидаясь.
        #expect(seconds < 5)
        #expect(progressSeen.value < 0.5)
    }

    @Test func frameStatsCountProcessedFrames() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "frame-stats", seconds: 1, audio: false))
        let state = VideoRenderState()
        let processor = try await FrameProcessor.make(asset: asset, state: state, purpose: .preview(maxShortSide: nil))
        #expect(state.takeFrameStats().count == 0)
        let frame = CIImage(color: .gray).cropped(to: CGRect(origin: .zero, size: processor.geometry.displaySize))
        for i in 0..<7 { _ = processor.process(frame, time: Double(i) / 30) }
        let stats = state.takeFrameStats()
        #expect(stats.count == 7)
        #expect(stats.buildSeconds.count == 7)
        #expect(state.takeFrameStats() == VideoRenderState.FrameStats(count: 0, buildSeconds: []))
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0.0
    var value: Double { lock.withLock { _value } }
    func set(_ v: Double) { lock.withLock { _value = max(_value, v) } }
}
