@preconcurrency import AVFoundation
import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation
import Testing

/// Композиция: один движок для фото и видео, CC = 0 = оригинал, split, поворот.
///
/// Пороги (docs/plan.md, раздел 4.3):
/// - кадр композиции (результат) против `Pipeline` на том же кадре как фото: средняя разница ≤ 1.0,
///   p99 ≤ 4 (единицы 0…255; фото проходит лишнее 8-битное округление входа);
/// - CC = 0: кадр «результат» побайтно равен кадру «оригинал»; оригинал против декодированного
///   кадра трека (`AVAssetReaderTrackOutput` BGRA), повёрнутого на 90°: средняя ≤ 1.5, p99 ≤ 12
///   (YUV → RGB в разных местах: VideoToolbox без управления цветом против Core Image);
/// - split: столбцы левее линии равны оригиналу, правее — результату (средняя ≤ 0.1, p99 ≤ 1:
///   при отдельном рендере Core Image выбирает другие промежуточные форматы), середины
///   сторон заметно различаются; линия 10–90 %.
@Suite(.serialized)
struct CompositionTests {
    static func analyzedState(_ asset: AVAsset, cc: Double? = nil) async throws -> VideoRenderState {
        let timeline = try await VideoAnalyzer().analyze(asset: asset)
        var params = timeline.params
        if let cc { params[.colorCorrection] = cc }
        return VideoRenderState(timeline: timeline, params: params)
    }

    @Test func compositionFrameEqualsPipelineOnPhoto() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "pipeline"))
        let state = try await Self.analyzedState(asset)
        #expect(state.params[.colorCorrection] > 0.3)
        let index = 20
        let original = try #require(try await TestVideo.frames(asset: asset, state: state, mode: .original, indices: [index])[index])
        let result = try #require(try await TestVideo.frames(asset: asset, state: state, mode: .result, indices: [index])[index])
        // Тот же кадр как фото: оригинал композиции → Pipeline с моделью этого времени.
        let snapshot = state.snapshot()
        let (a, b, w) = snapshot.timeline.bracket(at: original.time)
        let photo = Frame.render(Pipeline().apply(snapshot.params, blending: a, b, weight: w, to: original.ciImage),
                                 colorSpace: original.colorSpace)
        let diff = result.difference(photo)
        print(String(format: "композиция vs фото: средняя %.3f, p99 %d, макс %d", diff.mean, diff.p99, diff.max))
        #expect(diff.mean <= 1.0)
        #expect(diff.p99 <= 4)
        // И это действительно коррекция, а не оригинал.
        #expect(result.difference(original).mean > 5)
    }

    @Test func zeroCorrectionIsOriginal() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "cc0"))
        let state = try await Self.analyzedState(asset, cc: 0)
        var params = Params()
        params[.colorCorrection] = 0
        state.params = params
        let indices: Set<Int> = [0, 15, 59]
        let result = try await TestVideo.frames(asset: asset, state: state, mode: .result, indices: indices)
        let original = try await TestVideo.frames(asset: asset, state: state, mode: .original, indices: indices)
        let decoded = try await TestVideo.decodedFrames(asset: asset, indices: indices)
        for i in indices {
            let r = try #require(result[i]), o = try #require(original[i]), d = try #require(decoded[i])
            #expect(r.rgb == o.rgb, "кадр \(i)")
            // Экранная ориентация: 180×320, декодированный кадр 320×180 повёрнут на 90° по часовой.
            #expect(o.width == 180 && o.height == 320)
            let diff = o.difference(d.rotatedClockwise())
            print(String(format: "кадр %d: оригинал композиции vs декодированный: средняя %.3f, p99 %d", i, diff.mean, diff.p99))
            #expect(diff.mean <= 1.5)
            #expect(diff.p99 <= 12)
        }
    }

    @Test func splitColumns() throws {
        let image = CIImage(cgImage: WaterType.green.apply(to: SyntheticScene.seabed(width: 300, height: 200)).cgImage(noise: 0.004))
        let result = Analyzer().analyze(image)
        let renderer = FrameRenderer()
        let state = VideoRenderState(timeline: .constant(result), params: result.params)
        let original = Frame.render(renderer.render(image, time: 0, snapshot: { state.mode = .original; return state.snapshot() }()))
        let corrected = Frame.render(renderer.render(image, time: 0, snapshot: { state.mode = .result; return state.snapshot() }()))
        for x in [0.3, 0.5, 0.7] {
            state.mode = .split(x)
            let split = Frame.render(renderer.render(image, time: 0, snapshot: state.snapshot()))
            let line = Int((300 * x).rounded())
            let left = split.difference(original, columns: 0..<line), right = split.difference(corrected, columns: line..<300)
            print(String(format: "split %.1f: слева vs оригинал %.3f/p99 %d/макс %d, справа vs результат %.3f/p99 %d/макс %d",
                         x, left.mean, left.p99, left.max, right.mean, right.p99, right.max))
            #expect(left.mean <= 0.1 && left.p99 <= 1, "x \(x): слева оригинал")
            #expect(right.mean <= 0.1 && right.p99 <= 1, "x \(x): справа результат")
            #expect(split.difference(corrected, columns: 0..<line).mean > 3)
            #expect(split.difference(original, columns: line..<300).mean > 3)
        }
        // Линия ограничена 10–90 %.
        state.mode = .split(0.02)
        #expect(state.mode == .split(0.1))
        state.mode = .split(0.99)
        #expect(state.mode == .split(0.9))
        #expect(CompareMode.clampedSplit(.nan) == 0.5)
        // Удержание = оригинал, режим не меняется.
        state.isHoldingOriginal = true
        #expect(state.snapshot().mode == .original)
        state.isHoldingOriginal = false
        #expect(state.snapshot().mode == .split(0.9))
    }

    /// Split на кадре композиции (экранные координаты повёрнутого ролика).
    @Test func splitInComposition() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "split"))
        let state = try await Self.analyzedState(asset)
        let i = 10
        let original = try #require(try await TestVideo.frames(asset: asset, state: state, mode: .original, indices: [i])[i])
        let result = try #require(try await TestVideo.frames(asset: asset, state: state, mode: .result, indices: [i])[i])
        let split = try #require(try await TestVideo.frames(asset: asset, state: state, mode: .split(0.4), indices: [i])[i])
        let line = Int((Double(split.width) * 0.4).rounded())
        let left = split.difference(original, columns: 0..<line), right = split.difference(result, columns: line..<split.width)
        #expect(left.mean <= 0.1 && left.p99 <= 1)
        #expect(right.mean <= 0.1 && right.p99 <= 1)
        #expect(split.difference(result, columns: 0..<line).mean > 3)
    }

    @Test func orientationTransformMatchesAVFoundation() async throws {
        // Своё применение preferredTransform (запасной путь, если обработчик получит кадр без поворота)
        // совпадает с поворотом AVFoundation.
        let asset = AVURLAsset(url: try await TestVideo.make(name: "orient", seconds: 0.5))
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let geometry = try await VideoCompositionFactory.Geometry.load(track)
        #expect(geometry.displaySize == CGSize(width: 180, height: 320))
        let decoded = try #require(try await TestVideo.decodedFrames(asset: asset, indices: [0])[0])
        let rotated = Frame.render(decoded.ciImage.transformed(by: geometry.orientationTransform), colorSpace: decoded.colorSpace)
        #expect(rotated.width == 180 && rotated.height == 320)
        // Геометрия: тот же поворот, что у байтов, повёрнутых вручную, и у AVFoundation (тот же порог, что для
        // декодированного кадра в zeroCorrectionIsOriginal: разные пути YUV → RGB).
        let manual = rotated.difference(decoded.rotatedClockwise())
        let byAVF = try #require(try await TestVideo.frames(asset: asset, state: VideoRenderState(), mode: .original, indices: [0])[0])
        let avf = rotated.difference(byAVF)
        print(String(format: "поворот: против ручного %.3f/макс %d, против AVFoundation %.3f/p99 %d", manual.mean, manual.max, avf.mean, avf.p99))
        #expect(manual.max <= 1)
        #expect(avf.mean <= 1.5 && avf.p99 <= 12)
    }

    @Test func previewScaleKeepsAspect() async throws {
        let asset = AVURLAsset(url: try await TestVideo.make(name: "scale", width: 640, height: 360, seconds: 0.5))
        let frames = try await TestVideo.frames(asset: asset, state: VideoRenderState(), mode: .original,
                                                purpose: .preview(maxShortSide: 180), indices: [0])
        let f = try #require(frames[0])
        #expect(f.width == 180 && f.height == 320)
    }
}
