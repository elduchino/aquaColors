@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import CoreImage
import Foundation
import Testing

/// Экспорт с уменьшением (1080p / 720p) и водяным знаком: размер, ориентация, битрейт, знак в кадре.
@Suite(.serialized)
struct ExportResizeTests {
    @Test func exportSizeNeverUpscalesAndIsEven() {
        let uhd = VideoCompositionFactory.Geometry(naturalSize: CGSize(width: 3840, height: 2160), preferredTransform: .identity)
        #expect(FrameProcessor.exportSize(geometry: uhd, maxShortSide: nil) == CGSize(width: 3840, height: 2160))
        #expect(FrameProcessor.exportSize(geometry: uhd, maxShortSide: 1080) == CGSize(width: 1920, height: 1080))
        #expect(FrameProcessor.exportSize(geometry: uhd, maxShortSide: 720) == CGSize(width: 1280, height: 720))
        // Выше исходного — без изменений.
        let hd = VideoCompositionFactory.Geometry(naturalSize: CGSize(width: 1280, height: 720), preferredTransform: .identity)
        #expect(FrameProcessor.exportSize(geometry: hd, maxShortSide: 1080) == CGSize(width: 1280, height: 720))
        // GoPro 2.7K: стороны чётные.
        let gopro = VideoCompositionFactory.Geometry(naturalSize: CGSize(width: 2704, height: 1520), preferredTransform: .identity)
        let size = FrameProcessor.exportSize(geometry: gopro, maxShortSide: 1080)
        #expect(Int(size.width) % 2 == 0 && Int(size.height) % 2 == 0)
        #expect(size.height == 1080)
        // Вертикальный ролик: короткая сторона экрана — ширина, естественный кадр повёрнут.
        let portrait = VideoCompositionFactory.Geometry(naturalSize: CGSize(width: 3840, height: 2160),
                                                        preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2160, ty: 0))
        #expect(FrameProcessor.exportSize(geometry: portrait, maxShortSide: 720) == CGSize(width: 1280, height: 720))
    }

    @Test func bitrateFollowsPixels() {
        #expect(VideoExporter.bitrate(source: 60_000_000, factor: 1, pixelRatio: 0.25) == 15_000_000)
        #expect(VideoExporter.bitrate(source: 60_000_000, factor: 1, pixelRatio: 1) == 60_000_000)
        #expect(VideoExporter.bitrate(source: 3_000_000, factor: 1, pixelRatio: 0.1) == 2_000_000)
        let bytes = VideoExporter.estimatedBytes(sourceVideoBitrate: 40_000_000, audioBitrate: 192_000, duration: 10, pixelRatio: 1)
        #expect(bytes == Int64((40_000_000.0 + 192_000) * 10 / 8))
    }

    @Test func exportDownscalesRotatedVideoWithWatermark() async throws {
        let source = try await TestVideo.make(name: "resize-src", width: 640, height: 360, seconds: 1)
        let asset = AVURLAsset(url: source)
        let state = VideoRenderState(timeline: try await VideoAnalyzer().analyze(asset: asset))
        state.watermark = Watermark(text: "Dive Color Corrector")
        let destination = TestVideo.folder.appendingPathComponent("resize-out.mp4")
        try? FileManager.default.removeItem(at: destination)
        var exporter = VideoExporter()
        exporter.maxShortSide = 180
        let result = try await exporter.export(asset: asset, state: state, to: destination)
        #expect(result.frames == 30)
        let out = try await ExportTests.facts(destination), src = try await ExportTests.facts(source)
        #expect(out.naturalSize == CGSize(width: 320, height: 180))
        #expect(out.transform.a == src.transform.a && out.transform.b == src.transform.b)
        #expect(out.audio == src.audio)

        // Знак — в правом нижнем углу экранного кадра; вверху слева кадр совпадает с результатом без знака.
        let marked = try #require(try await TestVideo.frames(asset: AVURLAsset(url: destination), state: VideoRenderState(), mode: .original, indices: [15])[15])
        let plainState = VideoRenderState(timeline: state.timeline)
        let plainURL = TestVideo.folder.appendingPathComponent("resize-plain.mp4")
        try? FileManager.default.removeItem(at: plainURL)
        _ = try await exporter.export(asset: asset, state: plainState, to: plainURL)
        let plain = try #require(try await TestVideo.frames(asset: AVURLAsset(url: plainURL), state: VideoRenderState(), mode: .original, indices: [15])[15])
        #expect(marked.width == 180 && marked.height == 320)
        let w = marked.width, h = marked.height
        let corner = marked.difference(plain, columns: (w * 2 / 3)..<w)
        let left = marked.difference(plain, columns: 0..<(w / 3))
        print(String(format: "знак: правая треть %.2f, левая %.2f", corner.mean, left.mean))
        #expect(corner.max > 40)
        #expect(left.mean < 1)
        _ = h
    }
}
