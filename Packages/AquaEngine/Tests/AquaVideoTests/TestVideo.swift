@preconcurrency import AVFoundation
import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation

/// Синтетические ролики для тестов: «дно» под водой, метка в углу (для проверки поворота),
/// `preferredTransform` с поворотом 90° (как у GoPro владельца) и дорожка AAC.
enum TestVideo {
    static let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aquavideo-tests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Пишет ролик и возвращает его URL. Кадр `i` — «дно» под `water` с яркостью `brightness(i)`.
    static func make(
        name: String, width: Int = 320, height: Int = 180, seconds: Double = 2, fps: Int32 = 30,
        codec: AVVideoCodecType = .hevc, rotated: Bool = true, audio: Bool = true,
        water: WaterType = .tropical
    ) async throws -> URL {
        let url = folder.appendingPathComponent("\(name).mp4")
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        video.expectsMediaDataInRealTime = false
        if rotated {
            // Как у вертикального ролика: поворот на 90° и сдвиг на высоту кадра.
            video.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        var audioInput: AVAssetWriterInput?
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let generator = Generator(
            base: water.apply(to: SyntheticScene.seabed(width: width, height: height)), width: width, height: height,
            frames: Int(seconds * Double(fps)), fps: fps, audioSamples: audio ? Int(seconds * 44_100) : 0)
        // Обе дорожки по запросу писателя (он чередует их и иначе может ждать одну, пока пишем другую).
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            group.enter()
            let videoBox = InputBox(video), audioBox = audioInput.map(InputBox.init)
            video.requestMediaDataWhenReady(on: DispatchQueue(label: "test.video")) {
                while videoBox.input.isReadyForMoreMediaData {
                    guard let (buffer, time) = generator.nextFrame(pool: adaptor.pixelBufferPool!) else {
                        videoBox.finish { group.leave() }
                        return
                    }
                    adaptor.append(buffer, withPresentationTime: time)
                }
            }
            if let audioBox {
                group.enter()
                audioBox.input.requestMediaDataWhenReady(on: DispatchQueue(label: "test.audio")) {
                    while audioBox.input.isReadyForMoreMediaData {
                        guard let sample = generator.nextAudio() else {
                            audioBox.finish { group.leave() }
                            return
                        }
                        audioBox.input.append(sample)
                    }
                }
            }
            group.notify(queue: .global()) { continuation.resume() }
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VideoError.writerFailed("test video") }
        return url
    }

    /// Кадры композиции (BGRA, Rec.709) в режиме `mode`: [номер кадра → байты RGBA сверху вниз].
    static func frames(
        asset: AVAsset, state: VideoRenderState, mode: CompareMode, purpose: VideoCompositionFactory.Purpose = .preview(maxShortSide: nil),
        indices: Set<Int>
    ) async throws -> [Int: Frame] {
        let s = state.snapshot()
        let local = VideoRenderState(timeline: s.timeline, params: s.params, mode: mode)
        let composition = try await VideoCompositionFactory.make(asset: asset, state: local, purpose: purpose)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.videoComposition = composition
        reader.add(output)
        reader.startReading()
        var result: [Int: Frame] = [:]
        var i = 0
        while let sample = output.copyNextSampleBuffer() {
            defer { i += 1 }
            guard indices.contains(i), let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            result[i] = Frame(buffer, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        return result
    }

    /// Декодированные кадры трека без композиции (BGRA), без поворота.
    static func decodedFrames(asset: AVAsset, indices: Set<Int>) async throws -> [Int: Frame] {
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        reader.startReading()
        var result: [Int: Frame] = [:]
        var i = 0
        while let sample = output.copyNextSampleBuffer() {
            defer { i += 1 }
            guard indices.contains(i), let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            result[i] = Frame(buffer, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        return result
    }
}

/// Источник кадров и звука для тестового ролика. Каждый метод вызывается только своей очередью.
private final class Generator: @unchecked Sendable {
    let base: LinearImage
    let width: Int, height: Int, frames: Int, fps: Int32, audioSamples: Int
    let context = CIContext()
    private var frame = 0
    private var audio = 0
    private var format: CMAudioFormatDescription?

    init(base: LinearImage, width: Int, height: Int, frames: Int, fps: Int32, audioSamples: Int) {
        self.base = base
        self.width = width
        self.height = height
        self.frames = frames
        self.fps = fps
        self.audioSamples = audioSamples
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    }

    func nextFrame(pool: CVPixelBufferPool) -> (CVPixelBuffer, CMTime)? {
        guard frame < frames else { return nil }
        defer { frame += 1 }
        var image = CIImage(cgImage: base.cgImage(noise: 0.003, seed: UInt64(frame + 1)))
        // Метка поворота: белый квадрат в левом верхнем углу естественного кадра.
        let marker = CIImage(color: .white).cropped(to: CGRect(x: 0, y: height - height / 5, width: width / 8, height: height / 5))
        image = marker.composited(over: image)
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        CVBufferSetAttachment(buffer!, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer!, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer!, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        context.render(image, to: buffer!, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)
        return (buffer!, CMTime(value: CMTimeValue(frame), timescale: fps))
    }

    /// Синус 440 Гц, стерео, 16 бит, порциями по 0.1 с.
    func nextAudio() -> CMSampleBuffer? {
        guard audio < audioSamples else { return nil }
        let n = min(audioSamples - audio, 4_410)
        var samples = [Int16](repeating: 0, count: n * 2)
        for k in 0..<n {
            let v = Int16(8000 * sin(2 * Double.pi * 440 * Double(audio + k) / 44_100))
            samples[2 * k] = v
            samples[2 * k + 1] = v
        }
        var block: CMBlockBuffer?
        let bytes = n * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: n,
            presentationTimeStamp: CMTime(value: CMTimeValue(audio), timescale: 44_100),
            packetDescriptions: nil, sampleBufferOut: &sample)
        audio += n
        return sample
    }
}

/// Вход записи: закрывается один раз.
private final class InputBox: @unchecked Sendable {
    let input: AVAssetWriterInput
    private var finished = false
    init(_ input: AVAssetWriterInput) { self.input = input }
    func finish(_ done: () -> Void) {
        guard !finished else { return }
        finished = true
        input.markAsFinished()
        done()
    }
}

/// Кадр как байты RGB (строки сверху вниз).
struct Frame: Sendable {
    var width: Int
    var height: Int
    var rgb: [UInt8]
    var time: Double
    /// Как понимать байты: пометка буфера композиции («HDTV» — Rec.709 по вложениям) или Rec.709 CG.
    var colorSpace: CGColorSpace = Frame.rec709

    static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!

    init(width: Int, height: Int, rgb: [UInt8], time: Double = 0, colorSpace: CGColorSpace = Frame.rec709) {
        self.width = width
        self.height = height
        self.rgb = rgb
        self.time = time
        self.colorSpace = colorSpace
    }

    init(_ buffer: CVPixelBuffer, time: Double) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let s = y * rowBytes + x * 4, d = (y * width + x) * 3
                rgb[d] = p[s + 2]; rgb[d + 1] = p[s + 1]; rgb[d + 2] = p[s]
            }
        }
        self.rgb = rgb
        self.time = time
        colorSpace = CIImage(cvPixelBuffer: buffer).colorSpace ?? Frame.rec709
    }

    /// Кадр как CIImage (Rec.709), начало координат внизу слева.
    var ciImage: CIImage {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { rgba[i * 4] = rgb[i * 3]; rgba[i * 4 + 1] = rgb[i * 3 + 1]; rgba[i * 4 + 2] = rgb[i * 3 + 2] }
        return CIImage(bitmapData: Data(rgba), bytesPerRow: width * 4, size: CGSize(width: width, height: height), format: .RGBA8,
                       colorSpace: colorSpace)
    }

    static func render(_ input: CIImage, colorSpace: CGColorSpace = Frame.rec709) -> Frame {
        let extent = input.extent.integral
        let image = input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let w = Int(extent.width), h = Int(extent.height)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes {
            RenderedImage.context.render(image, toBitmap: $0.baseAddress!, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
                                         colorSpace: colorSpace)
        }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2] }
        return Frame(width: w, height: h, rgb: rgb, colorSpace: colorSpace)
    }

    /// Средняя и максимальная разница по каналам (в единицах 0…255) по столбцам `columns`.
    func difference(_ other: Frame, columns: Range<Int>? = nil) -> (mean: Double, max: Int, p99: Int) {
        precondition(width == other.width && height == other.height, "размеры \(width)×\(height) и \(other.width)×\(other.height)")
        let cols = columns ?? 0..<width
        var histogram = [Int](repeating: 0, count: 256)
        var sum = 0, count = 0, mx = 0
        for y in 0..<height {
            for x in cols {
                for c in 0..<3 {
                    let i = (y * width + x) * 3 + c
                    let d = abs(Int(rgb[i]) - Int(other.rgb[i]))
                    sum += d; count += 1; mx = max(mx, d); histogram[d] += 1
                }
            }
        }
        var cumulative = 0, p99 = 0
        for (d, n) in histogram.enumerated() {
            cumulative += n
            if Double(cumulative) >= Double(count) * 0.99 { p99 = d; break }
        }
        return (Double(sum) / Double(max(count, 1)), mx, p99)
    }

    /// Поворот на 90° по часовой (для сравнения с экранной ориентацией).
    func rotatedClockwise() -> Frame {
        var out = [UInt8](repeating: 0, count: rgb.count)
        let w2 = height, h2 = width
        for y in 0..<height {
            for x in 0..<width {
                let x2 = height - 1 - y, y2 = x
                for c in 0..<3 { out[(y2 * w2 + x2) * 3 + c] = rgb[(y * width + x) * 3 + c] }
            }
        }
        return Frame(width: w2, height: h2, rgb: out, time: time)
    }
}
