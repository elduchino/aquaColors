@preconcurrency import AVFoundation
import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation
import Testing

/// Экспорт: длительность, размер, ориентация, кодек, аудио passthrough, отмена без следов.
@Suite(.serialized)
struct ExportTests {
    struct Facts: Equatable {
        var duration: Double
        var naturalSize: CGSize
        var transform: CGAffineTransform
        var codec: FourCharCode
        var audio: [AudioStreamBasicDescription.Key]
        var audioSamples: Int
    }

    static func facts(_ url: URL) async throws -> Facts {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let (size, transform, formats) = try await video.load(.naturalSize, .preferredTransform, .formatDescriptions)
        var audio: [AudioStreamBasicDescription.Key] = []
        var samples = 0
        for track in try await asset.loadTracks(withMediaType: .audio) {
            for f in try await track.load(.formatDescriptions) {
                audio.append(.init(CMAudioFormatDescriptionGetStreamBasicDescription(f)!.pointee))
            }
            // Число аудиопакетов: при passthrough совпадает с исходником.
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            reader.startReading()
            while let s = output.copyNextSampleBuffer() { samples += CMSampleBufferGetNumSamples(s) }
        }
        return Facts(duration: try await asset.load(.duration).seconds, naturalSize: size, transform: transform,
                     codec: CMFormatDescriptionGetMediaSubType(formats[0]), audio: audio, audioSamples: samples)
    }

    @Test(arguments: [AVVideoCodecType.hevc, .h264])
    func exportKeepsGeometryCodecAndAudio(codec: AVVideoCodecType) async throws {
        let source = try await TestVideo.make(name: "export-src-\(codec.rawValue)", codec: codec)
        let asset = AVURLAsset(url: source)
        let timeline = try await VideoAnalyzer().analyze(asset: asset)
        let state = VideoRenderState(timeline: timeline)
        state.mode = .split(0.5) // экспорт всегда «результат», режим превью не влияет
        let destination = TestVideo.folder.appendingPathComponent("export-out-\(codec.rawValue).mp4")
        try? FileManager.default.removeItem(at: destination)
        let progress = ProgressLog()
        let result = try await VideoExporter().export(asset: asset, state: state, to: destination) { progress.add($0) }
        #expect(result.frames == 60)

        let src = try await Self.facts(source), out = try await Self.facts(destination)
        print("экспорт \(codec.rawValue): \(out.naturalSize) \(out.transform) \(out.duration) с")
        #expect(abs(out.duration - src.duration) <= 1.0 / 30 + 1e-3)
        #expect(out.naturalSize == src.naturalSize)
        #expect(out.transform == src.transform)
        #expect(out.codec == src.codec)
        #expect(!src.audio.isEmpty)
        #expect(out.audio == src.audio)
        #expect(out.audioSamples == src.audioSamples)
        // Прогресс растёт и не доходит до 1 раньше закрытия файла (последнее значение — 1).
        let values = progress.values
        #expect(values.last == 1)
        #expect(values.dropLast().allSatisfy { $0 < 1 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })

        // Экспорт — результат, а не оригинал и не split; ориентация та же, что у исходника.
        let probe = VideoRenderState()
        let exported = try #require(try await TestVideo.frames(asset: AVURLAsset(url: destination), state: probe, mode: .original, indices: [30])[30])
        let corrected = try #require(try await TestVideo.frames(asset: asset, state: VideoRenderState(timeline: timeline), mode: .result, indices: [30])[30])
        let diff = exported.difference(corrected)
        print(String(format: "экспорт vs превью-результат: средняя %.2f", diff.mean))
        #expect(diff.mean <= 3)
    }

    @Test func cancelLeavesNoFiles() async throws {
        let source = try await TestVideo.make(name: "cancel-src", width: 640, height: 360, seconds: 4)
        let asset = AVURLAsset(url: source)
        let state = VideoRenderState(timeline: try await VideoAnalyzer().analyze(asset: asset))
        let folder = TestVideo.folder.appendingPathComponent("cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("out.mp4")
        let started = ProgressLog()
        let task = Task {
            try await VideoExporter().export(asset: asset, state: state, to: destination) { started.add($0) }
        }
        // Отмена посреди записи.
        while (started.values.last ?? 0) < 0.2 { try await Task.sleep(nanoseconds: 5_000_000) }
        task.cancel()
        let outcome = await task.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left.isEmpty, "остались файлы: \(left)")
        #expect((started.values.last ?? 0) < 1)
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Double] = []
    func add(_ v: Double) { lock.withLock { _values.append(v) } }
    var values: [Double] { lock.withLock { _values } }
}

extension AudioStreamBasicDescription {
    /// Сравнимые поля формата аудио.
    struct Key: Equatable {
        var format: AudioFormatID, rate: Float64, channels: UInt32, framesPerPacket: UInt32
        init(_ d: AudioStreamBasicDescription) {
            format = d.mFormatID; rate = d.mSampleRate; channels = d.mChannelsPerFrame; framesPerPacket = d.mFramesPerPacket
        }
    }
}
