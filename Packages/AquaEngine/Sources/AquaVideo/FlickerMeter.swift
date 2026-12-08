@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// Метрика мерцания («дыхания») коррекции во времени.
///
/// На каждом кадре — средние линейные каналы исходника `s` и результата `r` (кадр уменьшен).
/// Для соседних кадров: изменение исходника `Δln s`, результата `Δln r` (относительные, поэтому
/// усиления каналов сами по себе их не увеличивают; к среднему добавляется 0.01) и **добавленное коррекцией** `max_c |Δln r − Δln s|` —
/// при неизменной коррекции оно ≈ 0, при «дыхании» таймлайна растёт. Кадры смены сцены не учитываются.
public struct FlickerMetrics: Sendable, CustomStringConvertible {
    /// Средние каналы по кадрам (линейные).
    public var times: [Double]
    public var source: [SIMD3<Double>]
    public var result: [SIMD3<Double>]
    /// По кадрам 1…n−1: max по каналам |Δln|.
    public var sourceChange: [Double]
    public var resultChange: [Double]
    public var addedChange: [Double]

    public init(times: [Double], source: [SIMD3<Double>], result: [SIMD3<Double>], sceneCuts: [Double] = []) {
        self.times = times
        self.source = source
        self.result = result
        sourceChange = []
        resultChange = []
        addedChange = []
        let n = min(source.count, result.count)
        guard n > 1 else { return }
        // +0.01 (1 % белого): почти пустой канал (красный в синей воде) не раздувает относительные изменения шумом.
        func ln(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(log(max(v.x, 0) + 0.01), log(max(v.y, 0) + 0.01), log(max(v.z, 0) + 0.01)) }
        for i in 1..<n {
            // Кадр смены сцены — скачок исходника, его не считаем.
            if sceneCuts.contains(where: { abs($0 - times[i]) < 1e-3 }) { continue }
            let s = ln(source[i]) - ln(source[i - 1])
            let r = ln(result[i]) - ln(result[i - 1])
            func maxAbs(_ v: SIMD3<Double>) -> Double { max(abs(v.x), abs(v.y), abs(v.z)) }
            sourceChange.append(maxAbs(s))
            resultChange.append(maxAbs(r))
            addedChange.append(maxAbs(r - s))
        }
    }

    static func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
    static func percentile(_ v: [Double], _ q: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(Int(Double(s.count - 1) * q), s.count - 1)]
    }

    public var meanSourceChange: Double { Self.mean(sourceChange) }
    public var meanResultChange: Double { Self.mean(resultChange) }
    public var meanAddedChange: Double { Self.mean(addedChange) }
    public var p99AddedChange: Double { Self.percentile(addedChange, 0.99) }
    public var maxAddedChange: Double { addedChange.max() ?? 0 }

    public var description: String {
        String(format: "Δисходник %.4f, Δрезультат %.4f, добавлено: среднее %.4f, p99 %.4f, макс %.4f",
               meanSourceChange, meanResultChange, meanAddedChange, p99AddedChange, maxAddedChange)
    }

    /// Средние каналы каждого кадра в режиме `mode` (кадр уменьшен до `maxShortSide`): кадры трека →
    /// тот же `FrameProcessor`, что у превью (без композиции — она удерживает память на каждый экземпляр).
    public static func channelMeans(
        asset: AVAsset, state: VideoRenderState, mode: CompareMode, renderer: FrameRenderer = FrameRenderer(),
        maxShortSide: Double = 270
    ) async throws -> (times: [Double], means: [SIMD3<Double>]) {
        let s = state.snapshot()
        let local = VideoRenderState(timeline: s.timeline, params: s.params, mode: mode)
        let processor = try await FrameProcessor.make(
            asset: asset, state: local, purpose: .preview(maxShortSide: maxShortSide), renderer: renderer)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        let hdr = try await VideoCompositionFactory.isHDR(track)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: VideoCompositionFactory.decoderSettings(hdr: hdr))
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "start") }
        var times: [Double] = []
        var means: [SIMD3<Double>] = []
        while true {
            try Task.checkCancellation()
            let done: Bool = autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return true }
                if let buffer = CMSampleBufferGetImageBuffer(sample) {
                    let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    times.append(time)
                    means.append(linearMean(processor.process(CIImage(cvPixelBuffer: buffer), time: time)))
                }
                return false
            }
            if done { break }
        }
        if reader.status == .failed { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "read") }
        return (times, means)
    }

    /// Средний линейный цвет кадра (Rec.709 линейный; пометка буфера учитывается — SDR и HDR-источники).
    public static func linearMean(_ buffer: CVPixelBuffer) -> SIMD3<Double> {
        linearMean(CIImage(cvPixelBuffer: buffer))
    }

    /// Средний линейный цвет кадра (Rec.709 линейный).
    public static func linearMean(_ image: CIImage) -> SIMD3<Double> {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var pixels = [Float](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { raw in
            context.render(image, toBitmap: raw.baseAddress!, rowBytes: w * 16, bounds: image.extent, format: .RGBAf,
                           colorSpace: linear709)
        }
        var sum = SIMD3<Double>(repeating: 0)
        for i in 0..<(w * h) {
            sum += SIMD3(Double(pixels[i * 4]), Double(pixels[i * 4 + 1]), Double(pixels[i * 4 + 2]))
        }
        return sum / Double(max(w * h, 1))
    }

    static let context = CIContext(options: [.cacheIntermediates: false])
    static let linear709 = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
}
