@preconcurrency import AVFoundation
import AquaEngine
import CoreImage
import CoreVideo
import Foundation

/// Анализ ролика перед первым показом → `VideoTimeline`.
///
/// Ролик читается один раз (`AVAssetReader` + композиция `.analysis`: кадры уже повёрнуты и уменьшены
/// до 512 px по длинной стороне — столько же берёт `Analyzer`). Для каждого кадра считается отпечаток
/// (гистограммы) и ищется смена сцены; `Analyzer` запускается на ключевых кадрах (`keyframesPerSecond`)
/// и на первом кадре каждой новой сцены — параллельно, пока чтение идёт дальше.
public struct VideoAnalyzer: Sendable {
    /// Ключевых кадров в секунду (бриф: 2–4).
    public var keyframesPerSecond = 3.0
    public var builder = TimelineBuilder()
    public var detector = SceneCutDetector()

    public init() {}

    /// - Parameter progress: 0…1 по времени прочитанных кадров (вызывается из фоновой очереди).
    /// Отмена — отменой задачи (`CancellationError`, проверяется на каждом кадре).
    public func analyze(asset: AVAsset, progress: (@Sendable (Double) -> Void)? = nil) async throws -> VideoTimeline {
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        // Без `AVVideoComposition`: кадры трека → тот же `FrameProcessor` (поворот, HDR → SDR, уменьшение до 512 px).
        // Композиция с CI-обработчиком удерживала 6–13 МБ на каждый анализ (см. CLAUDE.md «AquaVideo»).
        let processor = try await FrameProcessor.make(
            asset: asset, state: VideoRenderState(), purpose: .analysis(maxLongSide: Double(Analyzer.analysisLongSide)))
        let hdr = try await VideoCompositionFactory.isHDR(track)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: VideoCompositionFactory.decoderSettings(hdr: hdr))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoError.readerFailed("cannot add output") }
        reader.add(output)
        guard reader.startReading() else { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "startReading") }

        let frames = FrameSource(reader: reader, output: output, processor: processor)
        // Отмена — только проверкой `Task.isCancelled` между кадрами в цикле чтения: `cancelReading()` из обработчика
        // отмены попал бы на другую очередь во время `copyNextSampleBuffer()` — гонка в AVFoundation (как у экспорта,
        // см. CLAUDE.md «AquaVideo»). Чтение останавливается здесь, когда цикл уже вышел.
        do {
            let timeline = try await run(frames: frames, duration: duration, progress: progress)
            return timeline
        } catch {
            reader.cancelReading()
            throw error
        }
    }

    /// Ядро анализа по последовательности кадров (используется и тестами на синтетике).
    /// Кадры — в экранной ориентации, ≤ 512 px; `next()` возвращает `nil` в конце.
    public func analyze(
        frames: some FrameSequence, duration: Double, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> VideoTimeline {
        try await run(frames: frames, duration: duration, progress: progress)
    }

    private func run(
        frames: some FrameSequence, duration: Double, progress: (@Sendable (Double) -> Void)?
    ) async throws -> VideoTimeline {
        var detector = detector
        var cuts: [Double] = []
        var nextKeyframe = 0.0
        let interval = 1 / keyframesPerSecond
        let maxConcurrent = max(ProcessInfo.processInfo.activeProcessorCount - 1, 1)
        var lastTime = 0.0

        let samples = try await withThrowingTaskGroup(of: TimelineBuilder.Sample.self) { group in
            var samples: [TimelineBuilder.Sample] = []
            var running = 0
            while let frame = try frames.next() {
                try Task.checkCancellation()
                lastTime = frame.time
                let cut = detector.push(time: frame.time, signature: frame.signature)
                if cut { cuts.append(frame.time) }
                if cut || frame.time + 1e-6 >= nextKeyframe {
                    nextKeyframe = frame.time + interval
                    if running >= maxConcurrent, let done = try await group.next() {
                        samples.append(done)
                        running -= 1
                    }
                    let image = frame.image, time = frame.time, signature = frame.signature
                    group.addTask {
                        TimelineBuilder.Sample(time: time, result: Analyzer().analyze(image), signature: signature)
                    }
                    running += 1
                }
                if duration > 0 { progress?(min(frame.time / duration, 0.99)) }
            }
            for try await done in group { samples.append(done) }
            return samples
        }
        try Task.checkCancellation()
        progress?(1)
        return builder.build(samples: samples, sceneCuts: cuts, duration: max(duration, lastTime))
    }
}

/// Кадр для анализа: время, уменьшенный кадр (копия, не держит буфер декодера) и отпечаток.
public struct AnalysisFrame: @unchecked Sendable {
    public var time: Double
    public var image: CIImage
    public var signature: FrameSignature

    public init(time: Double, image: CIImage, signature: FrameSignature) {
        self.time = time
        self.image = image
        self.signature = signature
    }

    /// Кадр из CIImage (тесты, синтетика): рендер в BGRA8 Rec.709/sRGB для отпечатка.
    public init(time: Double, image: CIImage) {
        let extent = image.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            AnalysisFrame.context.render(image, toBitmap: raw.baseAddress!, rowBytes: w * 4, bounds: extent,
                                         format: .BGRA8, colorSpace: AnalysisFrame.rec709)
        }
        let signature = bytes.withUnsafeBytes { FrameSignature(bgra: $0, width: w, height: h, rowBytes: w * 4) }
        self.init(time: time, image: image, signature: signature)
    }

    static let context = CIContext(options: [.cacheIntermediates: false])
    static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
    static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
}

/// Последовательность кадров для анализа (чтение ролика или синтетика).
public protocol FrameSequence: Sendable {
    func next() throws -> AnalysisFrame?
}

/// Кадры из массива (тесты).
public final class ArrayFrameSequence: FrameSequence, @unchecked Sendable {
    private var frames: [AnalysisFrame]
    public init(_ frames: [AnalysisFrame]) { self.frames = frames.reversed() }
    public func next() throws -> AnalysisFrame? { frames.popLast() }
}

/// Кадры из `AVAssetReader`. Пиксели копируются: буферы декодера сразу возвращаются в пул.
final class FrameSource: FrameSequence, @unchecked Sendable {
    let reader: AVAssetReader
    let output: AVAssetReaderOutput
    let processor: FrameProcessor

    init(reader: AVAssetReader, output: AVAssetReaderOutput, processor: FrameProcessor) {
        self.reader = reader
        self.output = output
        self.processor = processor
    }

    func next() throws -> AnalysisFrame? {
        // Буферы и объекты CI в цикле чтения иначе копятся до конца задачи (пул автоосвобождения).
        try autoreleasepool { try read() }
    }

    private func read() throws -> AnalysisFrame? {
        guard let sample = output.copyNextSampleBuffer() else {
            if reader.status == .failed { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "read") }
            if reader.status == .cancelled { throw CancellationError() }
            return nil
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return try read() }
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        // Кадр читается с учётом его цветовой пометки (Rec.709 у SDR, HLG у HDR-источника) и копируется
        // в линейный Display P3 (float) — пространство `Analyzer`; буфер декодера сразу освобождается.
        let source = processor.process(CIImage(cvPixelBuffer: buffer), time: time)
        let w = Int(source.extent.width), h = Int(source.extent.height)
        var linear = Data(count: w * h * 16)
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        // Один проход по полному кадру (поворот, HDR → SDR, уменьшение) — в линейный P3 float; отпечаток
        // (BGRA Rec.709) считается уже с маленькой копии.
        linear.withUnsafeMutableBytes { raw in
            AnalysisFrame.context.render(source, toBitmap: raw.baseAddress!, rowBytes: w * 16, bounds: source.extent,
                                         format: .RGBAf, colorSpace: AnalysisFrame.linearP3)
        }
        let image = CIImage(bitmapData: linear, bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                            format: .RGBAf, colorSpace: AnalysisFrame.linearP3)
        bgra.withUnsafeMutableBytes { raw in
            AnalysisFrame.context.render(image, toBitmap: raw.baseAddress!, rowBytes: w * 4, bounds: image.extent,
                                         format: .BGRA8, colorSpace: AnalysisFrame.rec709)
        }
        let signature = bgra.withUnsafeBytes { FrameSignature(bgra: $0, width: w, height: h, rowBytes: w * 4) }
        return AnalysisFrame(time: time, image: image, signature: signature)
    }
}
