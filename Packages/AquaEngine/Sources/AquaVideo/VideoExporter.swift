@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import os

/// Экспорт ролика с коррекцией: `AVAssetReader` (кадры трека) → `FrameProcessor` (тот же путь кадра, что у превью,
/// режим «результат») → `AVAssetWriter`. Без `AVVideoComposition`: композиция с CI-обработчиком удерживает
/// в AVFoundation/Metal 6–13 МБ на каждый экземпляр (см. CLAUDE.md «AquaVideo»). Потоково, ролик целиком в память не грузится.
///
/// - видео: кодек как у исходника (HEVC → HEVC, иначе H.264), битрейт ≈ исходному, Rec.709 SDR,
///   размер и `preferredTransform` как у исходника (кадры пишутся в естественной ориентации);
/// - звук: passthrough (`outputSettings: nil`), без перекодирования;
/// - метаданные: дата съёмки, геометка, производитель/модель — если есть в исходнике;
/// - запись во временный файл рядом с результатом, на место результата — только после
///   успешного закрытия; при отмене и ошибке временный файл удаляется.
/// Прогресс — по времени записанных видеокадров, 1.0 — только после закрытия файла.
public struct VideoExporter: Sendable {
    public struct Result: Sendable {
        public var url: URL
        public var frames: Int
        public var seconds: Double
    }

    public var renderer: FrameRenderer
    /// Битрейт относительно исходного (1 — как у исходника).
    public var bitrateFactor = 1.0
    /// Разрешение: короткая сторона не больше (1080, 720); `nil` — как у исходника. Увеличения нет.
    /// Битрейт уменьшается пропорционально числу пикселей.
    public var maxShortSide: Double?

    public init(renderer: FrameRenderer = FrameRenderer()) {
        self.renderer = renderer
    }

    /// Контейнер по расширению исходника: MOV → MOV, остальное → MP4 (D4 в plan.md).
    public static func fileType(for url: URL) -> AVFileType {
        url.pathExtension.lowercased() == "mov" ? .mov : .mp4
    }

    public func export(
        asset: AVAsset, state: VideoRenderState, to destination: URL, fileType: AVFileType = .mp4,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Result {
        let started = ProcessInfo.processInfo.systemUptime
        let duration = try await asset.load(.duration)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let (formats, dataRate, frameRate, transform, naturalSize) = try await videoTrack.load(
            .formatDescriptions, .estimatedDataRate, .nominalFrameRate, .preferredTransform, .naturalSize)
        let processor = try await FrameProcessor.make(
            asset: asset, state: state.exportCopy(), purpose: .export, renderer: renderer, exportMaxShortSide: maxShortSide)
        let outputSize = processor.renderSize
        let pixelRatio = Double(outputSize.width * outputSize.height) / Double(max(naturalSize.width * naturalSize.height, 1))

        // Чтение: кадры декодера в естественной ориентации (HDR — 10 бит с пометкой HLG/PQ).
        let reader = try AVAssetReader(asset: asset)
        let hdr = try await VideoCompositionFactory.isHDR(videoTrack)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: VideoCompositionFactory.decoderSettings(hdr: hdr))
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []

        // Запись во временный файл в той же папке (перенос на место — без копирования).
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).partial")
            .appendingPathExtension(destination.pathExtension)
        try? FileManager.default.removeItem(at: temporary)
        let writer = try AVAssetWriter(outputURL: temporary, fileType: fileType)
        writer.metadata = try await Self.metadata(of: asset)

        let hevc = formats.first.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } ?? false
        let bitrate = Self.bitrate(source: Double(dataRate), factor: bitrateFactor, pixelRatio: pixelRatio)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate > 0 ? Double(frameRate) : 30,
            AVVideoAllowFrameReorderingKey: true,
        ]
        compression[AVVideoProfileLevelKey] = hevc ? (kVTProfileLevel_HEVC_Main_AutoLevel as String) : AVVideoProfileLevelH264HighAutoLevel
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: outputSize.width,
            AVVideoHeightKey: outputSize.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw VideoError.writerFailed("video input") }
        writer.add(videoInput)

        for track in audioTracks {
            let format = try await track.load(.formatDescriptions).first
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { continue }
            reader.add(output)
            writer.add(input)
            audioPairs.append((output, input))
        }

        let frameWriter = FrameWriter(
            input: videoInput, processor: processor, width: Int(outputSize.width), height: Int(outputSize.height))
        let job = ExportJob(reader: reader, writer: writer, temporary: temporary, frameWriter: frameWriter)
        let frames: Int
        do {
            frames = try await withTaskCancellationHandler {
                try await job.run(
                    video: (videoOutput, videoInput), audio: audioPairs, duration: duration.seconds, progress: progress)
            } onCancel: {
                job.cancel()
            }
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            job.stop()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        progress?(1)
        return Result(url: destination, frames: frames, seconds: ProcessInfo.processInfo.systemUptime - started)
    }

    /// Битрейт записи, бит/с: исходный × `factor` × доля пикселей (уменьшенное разрешение), не меньше 2 Мбит/с.
    public static func bitrate(source: Double, factor: Double, pixelRatio: Double) -> Double {
        max(source * factor * min(pixelRatio, 1), 2_000_000)
    }

    /// Оценка размера файла экспорта, байт: битрейт видео × длительность + звук как у исходника.
    public static func estimatedBytes(
        sourceVideoBitrate: Double, audioBitrate: Double, duration: Double, factor: Double = 1, pixelRatio: Double
    ) -> Int64 {
        let video = bitrate(source: sourceVideoBitrate, factor: factor, pixelRatio: pixelRatio)
        return Int64(((video + audioBitrate) * duration / 8).rounded())
    }

    /// Метаданные исходника, которые переносятся: дата съёмки, геометка, производитель, модель, ПО.
    static func metadata(of asset: AVAsset) async throws -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []
        let all = try await asset.load(.metadata)
        func copy(_ key: AVMetadataKey, as identifier: AVMetadataIdentifier) async {
            guard let item = AVMetadataItem.metadataItems(from: all, withKey: key, keySpace: .common).first,
                  let value = try? await item.load(.value) else { return }
            let out = AVMutableMetadataItem()
            out.identifier = identifier
            out.value = value
            out.extendedLanguageTag = "und"
            if identifier == .quickTimeMetadataCreationDate, let date = value as? Date {
                out.value = ISO8601DateFormatter().string(from: date) as NSString
            }
            items.append(out)
        }
        await copy(.commonKeyCreationDate, as: .quickTimeMetadataCreationDate)
        await copy(.commonKeyLocation, as: .quickTimeMetadataLocationISO6709)
        await copy(.commonKeyMake, as: .quickTimeMetadataMake)
        await copy(.commonKeyModel, as: .quickTimeMetadataModel)
        await copy(.commonKeySoftware, as: .quickTimeMetadataSoftware)
        // Дата съёмки из заголовка файла (mvhd), если в метаданных её нет (GoPro).
        if !items.contains(where: { $0.identifier == .quickTimeMetadataCreationDate }),
           let date = try await asset.load(.creationDate), let value = try? await date.load(.dateValue) {
            let out = AVMutableMetadataItem()
            out.identifier = .quickTimeMetadataCreationDate
            out.value = ISO8601DateFormatter().string(from: value) as NSString
            out.extendedLanguageTag = "und"
            items.append(out)
        }
        return items
    }
}

/// Перекачка reader → writer на своих очередях; отмена из любого потока.
final class ExportJob: @unchecked Sendable {
    let reader: AVAssetReader
    let writer: AVAssetWriter
    let temporary: URL
    let frameWriter: FrameWriter
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init(reader: AVAssetReader, writer: AVAssetWriter, temporary: URL, frameWriter: FrameWriter) {
        self.reader = reader
        self.writer = writer
        self.temporary = temporary
        self.frameWriter = frameWriter
    }

    var isCancelled: Bool { cancelled.withLock { $0 } }

    /// Запрос отмены из любого потока: только флаг. Чтение и запись останавливает `stop()`, когда очереди
    /// дорожек уже вышли из перекачки. `cancelReading()` во время `copyNextSampleBuffer()` на другой очереди —
    /// гонка внутри AVFoundation (двойное освобождение буфера, SIGTRAP в `CMVideoFormatDescriptionMatchesImageBuffer`
    /// / `sBufFinalize`; ловилось тестом отмены при параллельных тестах).
    func cancel() {
        cancelled.withLock { $0 = true }
    }

    /// Остановить чтение и запись и удалить временный файл. Только когда перекачка не идёт
    /// (после `run` или вместо него).
    func stop() {
        cancelled.withLock { $0 = true }
        if reader.status == .reading { reader.cancelReading() }
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: temporary)
    }

    func run(
        video: (AVAssetReaderOutput, AVAssetWriterInput), audio: [(AVAssetReaderOutput, AVAssetWriterInput)],
        duration: Double, progress: (@Sendable (Double) -> Void)?
    ) async throws -> Int {
        guard reader.startReading() else { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "startReading") }
        guard writer.startWriting() else { throw VideoError.writerFailed(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: .zero)

        let frames = OSAllocatedUnfairLock(initialState: 0)
        await withTaskGroup(of: Void.self) { group in
            let tracks = [TrackPair(output: video.0, input: video.1, isVideo: true)]
                + audio.map { TrackPair(output: $0.0, input: $0.1, isVideo: false) }
            for (index, track) in tracks.enumerated() {
                group.addTask { [self] in
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        let queue = DispatchQueue(label: "export.\(index)")
                        let pump = Pump(writer: self.writer, input: track.input, continuation: continuation)
                        if self.isCancelled { pump.finish(); return }
                        track.input.requestMediaDataWhenReady(on: queue) {
                            let input = track.input, output = track.output
                            while input.isReadyForMoreMediaData {
                                if self.isCancelled || self.reader.status != .reading {
                                    // И при отмене вход закрывается: иначе AVFoundation снова и снова вызывает этот
                                    // блок, а остальные дорожки ждут чередования и не вызываются (взаимная блокировка).
                                    pump.finish()
                                    return
                                }
                                // Каждый кадр в своём пуле автоосвобождения: иначе буферы копятся до конца блока.
                                let sample: CMSampleBuffer? = autoreleasepool {
                                    guard let sample = output.copyNextSampleBuffer() else { return nil }
                                    if track.isVideo {
                                        return self.frameWriter.append(sample) ? sample : nil
                                    }
                                    guard input.append(sample) else { return nil }
                                    return sample
                                }
                                guard let sample else {
                                    pump.finish()
                                    return
                                }
                                if track.isVideo {
                                    let count = frames.withLock { $0 += 1; return $0 }
                                    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                                    // До закрытия файла не больше 99 %.
                                    if duration > 0, count % 3 == 0 { progress?(min(t / duration, 0.99)) }
                                }
                            }
                        }
                    }
                }
            }
        }

        if isCancelled {
            stop()
            throw CancellationError()
        }
        if reader.status == .failed { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "read") }
        if writer.status == .failed { throw VideoError.writerFailed(writer.error?.localizedDescription ?? "write") }
        await writer.finishWriting()
        if isCancelled {
            stop()
            throw CancellationError()
        }
        guard writer.status == .completed else {
            throw VideoError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
        return frames.withLock { $0 }
    }
}

/// Кадр декодера → `FrameProcessor` (коррекция, HDR → SDR) → BGRA Rec.709 из пула записи → вход записи.
final class FrameWriter: @unchecked Sendable {
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let processor: FrameProcessor
    /// Пространство по вложениям Rec.709 буфера — как его понимают CoreVideo, AVFoundation и `CIImage(cvPixelBuffer:)`
    /// при чтении. `CGColorSpace.itur_709` (кривая камеры) давал кадр светлее на 4–15/255.
    private var colorSpace: CGColorSpace?

    init(input: AVAssetWriterInput, processor: FrameProcessor, width: Int, height: Int) {
        self.processor = processor
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
    }

    /// Вызывается только с очереди видеодорожки. Кадр без изображения пропускается (`true`).
    func append(_ sample: CMSampleBuffer) -> Bool {
        guard let source = CMSampleBufferGetImageBuffer(sample) else { return true }
        guard let pool = adaptor.pixelBufferPool else { return false }
        var target: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else { return false }
        CVBufferSetAttachment(target, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(target, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(target, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        let image = processor.process(CIImage(cvPixelBuffer: source), time: time.seconds)
        if colorSpace == nil {
            colorSpace = CVImageBufferCreateColorSpaceFromAttachments(CVBufferCopyAttachments(target, .shouldPropagate)!)?.takeRetainedValue()
                ?? CGColorSpace(name: CGColorSpace.itur_709)!
        }
        VideoCompositionFactory.context.render(image, to: target, bounds: CGRect(origin: .zero, size: processor.renderSize), colorSpace: colorSpace)
        return adaptor.append(target, withPresentationTime: time)
    }
}

/// Пара «выход чтения → вход записи». Каждой пользуется только одна очередь.
private struct TrackPair: @unchecked Sendable {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    let isVideo: Bool
}

/// Одна дорожка: помечает вход завершённым и возобновляет ожидание ровно один раз.
final class Pump: @unchecked Sendable {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(writer: AVAssetWriter, input: AVAssetWriterInput, continuation: CheckedContinuation<Void, Never>) {
        self.writer = writer
        self.input = input
        self.continuation = continuation
    }

    /// С очереди дорожки; срабатывает один раз. Вход закрывается, пока запись идёт (отмена записи — потом, в `stop()`).
    func finish() {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        if continuation != nil, writer.status == .writing {
            // После отмены записи вход закрывать нельзя (исключение AVFoundation).
            input.markAsFinished()
        }
        lock.unlock()
        continuation?.resume()
    }
}
