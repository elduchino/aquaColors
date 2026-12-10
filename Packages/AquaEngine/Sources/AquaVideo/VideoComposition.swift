@preconcurrency import AVFoundation
import AquaEngine
import CoreImage
import Foundation
import os

/// Что показывает кадр: результат, split «до | после» или оригинал (цикл S09 из ТЗ).
public enum CompareMode: Hashable, Sendable {
    case result
    /// Положение линии — доля ширины кадра слева направо; слева оригинал, справа результат.
    /// Ограничивается `CompareMode.splitRange`.
    case split(Double)
    case original

    /// Допустимые положения линии split (ТЗ, разд. 7).
    public static let splitRange: ClosedRange<Double> = 0.1...0.9

    public static func clampedSplit(_ x: Double) -> Double {
        min(max(x.isNaN ? 0.5 : x, splitRange.lowerBound), splitRange.upperBound)
    }
}

/// Состояние рендера, общее для UI и обработчика композиции. Меняется без пересоздания плеера:
/// обработчик читает снимок состояния на каждом кадре. Потокобезопасно (lock).
public final class VideoRenderState: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var params: Params
        public var timeline: VideoTimeline
        public var mode: CompareMode
        /// Водяной знак Free на результате (превью и экспорт); `nil` — без знака (Pro).
        public var watermark: Watermark?
    }

    private let lock = OSAllocatedUnfairLock()
    private var _params: Params
    private var _timeline: VideoTimeline
    private var _mode: CompareMode = .result
    private var _holdingOriginal = false
    private var _watermark: Watermark?
    private var frameTimes: [Double] = []
    private var buildTimes: [Double] = []
    private var pendingCount = 0
    private var pendingBuildTimes: [Double] = []

    public init(timeline: VideoTimeline = .identity, params: Params? = nil, mode: CompareMode = .result) {
        _timeline = timeline
        _params = params ?? timeline.params
        _mode = mode
    }

    public var params: Params {
        get { lock.withLock { _params } }
        set { lock.withLock { _params = newValue } }
    }

    public var timeline: VideoTimeline {
        get { lock.withLock { _timeline } }
        set { lock.withLock { _timeline = newValue } }
    }

    public var mode: CompareMode {
        get { lock.withLock { _mode } }
        set {
            let value: CompareMode = if case .split(let x) = newValue { .split(CompareMode.clampedSplit(x)) } else { newValue }
            lock.withLock { _mode = value }
        }
    }

    /// Водяной знак на результате (Free). Меняется без пересоздания плеера, как и `params`.
    public var watermark: Watermark? {
        get { lock.withLock { _watermark } }
        set { lock.withLock { _watermark = newValue } }
    }

    /// Удержание пальцем на кадре: временно оригинал, режим не меняется.
    public var isHoldingOriginal: Bool {
        get { lock.withLock { _holdingOriginal } }
        set { lock.withLock { _holdingOriginal = newValue } }
    }

    public func snapshot() -> Snapshot {
        lock.withLock {
            Snapshot(params: _params, timeline: _timeline, mode: _holdingOriginal ? .original : _mode, watermark: _watermark)
        }
    }

    /// Копия для экспорта: те же параметры, таймлайн и знак, режим «результат».
    public func exportCopy() -> VideoRenderState {
        let s = snapshot()
        let copy = VideoRenderState(timeline: s.timeline, params: s.params, mode: .result)
        copy.watermark = s.watermark
        return copy
    }

    // MARK: Замеры

    func recordFrame(buildSeconds: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            frameTimes.append(now)
            buildTimes.append(buildSeconds)
            if frameTimes.count > 120 { frameTimes.removeFirst(); buildTimes.removeFirst() }
            pendingCount += 1
            pendingBuildTimes.append(buildSeconds)
            if pendingBuildTimes.count > 600 { pendingBuildTimes.removeFirst() }
        }
    }

    /// Кадры, обработанные с прошлого вызова: число и время построения каждого (не больше 600 последних), с.
    /// По ним приложение решает, тянет ли устройство превью в полном размере (авто-1080p).
    public struct FrameStats: Sendable, Equatable {
        public var count: Int
        public var buildSeconds: [Double]

        public init(count: Int, buildSeconds: [Double]) {
            self.count = count
            self.buildSeconds = buildSeconds
        }
    }

    public func takeFrameStats() -> FrameStats {
        lock.withLock {
            defer {
                pendingCount = 0
                pendingBuildTimes.removeAll(keepingCapacity: true)
            }
            return FrameStats(count: pendingCount, buildSeconds: pendingBuildTimes)
        }
    }

    /// Кадров в секунду, которые обработчик композиции выдал за последнюю секунду.
    public var renderedFPS: Double {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock { Double(frameTimes.filter { now - $0 <= 1 }.count) }
    }

    /// Среднее время построения кадра в обработчике (граф CI, включая LUT), мс, по последним кадрам.
    public var averageBuildMilliseconds: Double {
        lock.withLock { buildTimes.isEmpty ? 0 : buildTimes.reduce(0, +) / Double(buildTimes.count) * 1000 }
    }
}

/// Кадр → кадр: тот же `Pipeline`, что для фото, плюс split и оригинал. Используется обработчиком
/// композиции (превью и экспорт), тестами и video-bench.
public struct FrameRenderer: Sendable {
    /// Как модель кадра попадает в LUT (решение этапа 2, см. CLAUDE.md «AquaVideo»).
    public enum LUTStrategy: String, Sendable, CaseIterable {
        /// LUT на каждый кадр из интерполированной модели. Точно, но LUT строится на каждом кадре.
        case perFrame
        /// Модель квантуется по времени (шаг `quantizationStep`), LUT берутся из кэша.
        case quantized
        /// Два LUT соседних ключевых кадров, результаты смешиваются по весу кадра (`Pipeline.apply(…blend:)`).
        case keyframeBlend
    }

    public var lutStrategy: LUTStrategy
    /// Шаг квантования модели для `.quantized`, с.
    public var quantizationStep = 0.5

    public init(lutStrategy: LUTStrategy = .keyframeBlend) {
        self.lutStrategy = lutStrategy
    }

    /// `source` — кадр в экранной ориентации с началом в (0, 0).
    public func render(_ source: CIImage, time: Double, snapshot: VideoRenderState.Snapshot) -> CIImage {
        switch snapshot.mode {
        case .original:
            return source
        case .result:
            return marked(corrected(source, time: time, snapshot: snapshot), snapshot)
        case .split(let x):
            let extent = source.extent
            let lineX = extent.minX + (extent.width * CompareMode.clampedSplit(x)).rounded()
            let right = CGRect(x: lineX, y: extent.minY, width: extent.maxX - lineX, height: extent.height)
            // Один исходный кадр: слева он сам, справа — результат по тому же кадру.
            return marked(corrected(source, time: time, snapshot: snapshot), snapshot).cropped(to: right).composited(over: source)
        }
    }

    /// Водяной знак Free поверх результата (в экранной ориентации — в правом нижнем углу кадра).
    private func marked(_ image: CIImage, _ snapshot: VideoRenderState.Snapshot) -> CIImage {
        snapshot.watermark?.apply(to: image) ?? image
    }

    public func corrected(_ source: CIImage, time: Double, snapshot: VideoRenderState.Snapshot) -> CIImage {
        let pipeline = Pipeline()
        let timeline = snapshot.timeline
        switch lutStrategy {
        case .perFrame:
            return pipeline.apply(snapshot.params, analysis: timeline.analysis(at: time), to: source)
        case .quantized:
            let q = (time / quantizationStep).rounded() * quantizationStep
            // Квант не должен перескочить смену сцены.
            let t = timeline.scene(at: q) == timeline.scene(at: time) ? q : time
            return pipeline.apply(snapshot.params, analysis: timeline.analysis(at: t), to: source)
        case .keyframeBlend:
            let (a, b, w) = timeline.bracket(at: time)
            return pipeline.apply(snapshot.params, blending: a, b, weight: w, to: source)
        }
    }
}

/// Обработка одного кадра — тело CI-обработчика композиции. Вынесена отдельно, чтобы тот же путь
/// работал и без композиции: превью через `AVPlayerItemVideoOutput` (симулятор iOS 27 не запускает
/// в `AVPlayer` композиции с CI-обработчиком, ошибка −12784; см. CLAUDE.md «AquaVideo»).
public struct FrameProcessor: Sendable {
    public let purpose: VideoCompositionFactory.Purpose
    public let geometry: VideoCompositionFactory.Geometry
    /// Источник HDR (HLG/PQ) и есть свой перевод в SDR (iOS 18+ / macOS 15+).
    public let isHDR: Bool
    /// Размер выходного кадра.
    public let renderSize: CGSize
    public let renderer: FrameRenderer
    public let state: VideoRenderState
    private let scale: Double
    /// Поворот экранного кадра экспорта (после уменьшения) обратно в естественную ориентацию.
    private let exportOrientation: CGAffineTransform

    public static func make(
        asset: AVAsset, state: VideoRenderState, purpose: VideoCompositionFactory.Purpose, renderer: FrameRenderer = FrameRenderer(),
        exportMaxShortSide: Double? = nil
    ) async throws -> FrameProcessor {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoError.noVideoTrack
        }
        let geometry = try await VideoCompositionFactory.Geometry.load(track)
        // Свой перевод HDR → SDR нужен iOS 18+ (`CIToneMapHeadroom`); на iOS 17 — перевод AVFoundation.
        let hdr = try await VideoCompositionFactory.isHDR(track) && VideoCompositionFactory.canToneMap
        return FrameProcessor(purpose: purpose, geometry: geometry, isHDR: hdr, renderer: renderer, state: state,
                              exportMaxShortSide: exportMaxShortSide)
    }

    /// `exportMaxShortSide` — только для `.export`: уменьшить кадр до этой короткой стороны (1080p, 720p).
    /// Больше исходной не бывает: увеличение не делается.
    public init(
        purpose: VideoCompositionFactory.Purpose, geometry: VideoCompositionFactory.Geometry, isHDR: Bool,
        renderer: FrameRenderer, state: VideoRenderState, exportMaxShortSide: Double? = nil
    ) {
        self.purpose = purpose
        self.geometry = geometry
        self.isHDR = isHDR
        self.renderer = renderer
        self.state = state
        let display = geometry.displaySize
        var scale = 1.0
        switch purpose {
        case .preview(let maxShortSide):
            if let maxShortSide { scale = min(1, maxShortSide / min(display.width, display.height)) }
            renderSize = CGSize(width: (display.width * scale).rounded(), height: (display.height * scale).rounded())
        case .export:
            scale = Self.exportScale(geometry: geometry, maxShortSide: exportMaxShortSide)
            renderSize = Self.exportSize(geometry: geometry, maxShortSide: exportMaxShortSide)
        case .analysis(let maxLongSide):
            scale = min(1, maxLongSide / max(display.width, display.height))
            renderSize = CGSize(width: (display.width * scale).rounded(), height: (display.height * scale).rounded())
        }
        self.scale = scale
        exportOrientation = VideoCompositionFactory.Geometry(
            naturalSize: CGSize(width: (geometry.naturalSize.width * scale).rounded(), height: (geometry.naturalSize.height * scale).rounded()),
            preferredTransform: geometry.preferredTransform).orientationTransform
    }

    /// Масштаб экспорта при ограничении короткой стороны (не больше 1).
    public static func exportScale(geometry: VideoCompositionFactory.Geometry, maxShortSide: Double?) -> Double {
        guard let maxShortSide, maxShortSide > 0 else { return 1 }
        let display = geometry.displaySize
        return min(1, maxShortSide / min(display.width, display.height))
    }

    /// Размер кадров экспорта (естественная ориентация трека). При уменьшении стороны чётные — требование кодеков.
    public static func exportSize(geometry: VideoCompositionFactory.Geometry, maxShortSide: Double?) -> CGSize {
        let scale = exportScale(geometry: geometry, maxShortSide: maxShortSide)
        guard scale < 1 else { return geometry.naturalSize }
        func even(_ v: CGFloat) -> CGFloat { max(2, ((v * scale).rounded() / 2).rounded(.down) * 2) }
        return CGSize(width: even(geometry.naturalSize.width), height: even(geometry.naturalSize.height))
    }

    /// `source` — кадр декодера: в экранной ориентации (так его отдаёт композиция на текущих SDK)
    /// или в естественной (`AVPlayerItemVideoOutput`, старые SDK) — поворот тогда применяется здесь.
    public func process(_ source: CIImage, time: Double) -> CIImage {
        let started = ProcessInfo.processInfo.systemUptime
        let naturalSize = geometry.naturalSize
        let rotates = geometry.displaySize != naturalSize
        let orientation = geometry.orientationTransform
        var image = source
        // HDR → SDR до любых преобразований (заголовок `contentHeadroom` теряется на трансформациях).
        if isHDR { image = VideoCompositionFactory.toneMappedToSDR(image) }
        if rotates, image.extent.size == naturalSize {
            image = image.transformed(by: orientation)
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        image = VideoCompositionFactory.clampedToOutputGamut(image)
        if scale < 1 {
            image = VideoCompositionFactory.scaled(image, by: scale)
        }
        let output: CIImage
        switch purpose {
        case .analysis:
            output = image
        case .preview:
            output = renderer.render(image, time: time, snapshot: state.snapshot())
        case .export:
            var snapshot = state.snapshot()
            snapshot.mode = .result
            let corrected = renderer.render(image, time: time, snapshot: snapshot)
            output = rotates ? corrected.transformed(by: (scale < 1 ? exportOrientation : orientation).inverted()) : corrected
        }
        var final = output.cropped(to: CGRect(origin: .zero, size: renderSize))
        // Выход HDR-источника помечен HLG/PQ, но содержит SDR: без явного запаса 1.0 при записи
        // в HDR-буфер значения снова растягиваются в HDR.
        if isHDR { final = VideoCompositionFactory.markedSDR(final) }
        state.recordFrame(buildSeconds: ProcessInfo.processInfo.systemUptime - started)
        return final
    }
}

/// Сборка `AVVideoComposition` с CI-обработчиком — одна для превью, экспорта и анализа.
public enum VideoCompositionFactory {
    /// Один `CIContext` на процесс: обработчик композиции, экспорт, анализ. Новый контекст заново компилирует
    /// Metal-ядра Core Image, а скомпилированные варианты драйвер не отпускает.
    public static let context = CIContext(options: [.cacheIntermediates: false])

    public enum Purpose: Sendable {
        /// Превью в плеере: кадр в экранной ориентации, при `maxShortSide` уменьшается
        /// (например 1080 для 4K), обработка идёт на уменьшенном кадре.
        case preview(maxShortSide: Double?)
        /// Экспорт: полный размер в естественной ориентации трека; поворот задаёт `transform`
        /// дорожки записи (как у исходника).
        case export
        /// Уменьшенные кадры оригинала для анализа (без обработки).
        case analysis(maxLongSide: Double)
    }

    /// Геометрия видеотрека.
    public struct Geometry: Sendable, Equatable {
        public var naturalSize: CGSize
        public var preferredTransform: CGAffineTransform
        /// Размер на экране (после `preferredTransform`).
        public var displaySize: CGSize {
            let r = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
            return CGSize(width: abs(r.width).rounded(), height: abs(r.height).rounded())
        }

        public init(naturalSize: CGSize, preferredTransform: CGAffineTransform) {
            self.naturalSize = naturalSize
            self.preferredTransform = preferredTransform
        }

        public static func load(_ track: AVAssetTrack) async throws -> Geometry {
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            return Geometry(naturalSize: size, preferredTransform: transform)
        }

        /// `preferredTransform` в координатах Core Image (начало внизу слева): естественный кадр
        /// с началом в (0, 0) → экранный кадр с началом в (0, 0).
        public var orientationTransform: CGAffineTransform {
            // В координатах трека (начало сверху) → нормировать сдвиг; затем отражения по y на входе и выходе.
            let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
            let t = preferredTransform.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
            let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: displaySize.height)
            return flipIn.concatenating(t).concatenating(flipOut)
        }
    }

    public static func make(
        asset: AVAsset, state: VideoRenderState, purpose: Purpose, renderer: FrameRenderer = FrameRenderer()
    ) async throws -> AVVideoComposition {
        let processor = try await FrameProcessor.make(asset: asset, state: state, purpose: purpose, renderer: renderer)
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            request.finish(with: processor.process(request.sourceImage, time: request.compositionTime.seconds), context: VideoCompositionFactory.context)
        }
        composition.renderSize = processor.renderSize
        // MVP: результат всегда Rec.709 SDR (ТЗ, разд. 14).
        // SDR-источник: композиция объявлена Rec.709. HDR-источник (HLG, PQ): свойства не задаются —
        // иначе AVFoundation сам переводит HDR в SDR, причём по-разному: AVAssetReader обрезает
        // (красный подводной сцены пропадает), а генератор кадров и плеер делают тональную компрессию.
        // Без свойств обработчик везде получает один и тот же HDR-кадр и сам переводит его в SDR
        // (`toneMappedToSDR`); выход остаётся помечен как источник (значения уже в SDR-диапазоне),
        // в Rec.709 его переводит `VideoExporter`.
        if !processor.isHDR {
            composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        return composition
    }

    /// Формат кадров декодера для чтения трека без композиции (анализ, экспорт): 4:2:0 как у декодера, без перевода
    /// в BGRA на CPU; SDR — 8 бит, HDR — 10 бит (8 бит обрезали бы HDR). Цветовая пометка остаётся на буфере,
    /// её читает `CIImage`.
    public static func decoderSettings(hdr: Bool) -> [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    }

    /// HDR-трек: передаточная функция HLG или PQ.
    public static func isHDR(_ track: AVAssetTrack) async throws -> Bool {
        let formats = try await track.load(.formatDescriptions)
        return formats.contains { format in
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
                || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        }
    }

    static var canToneMap: Bool {
        if #available(iOS 18, macOS 15, *) { return true }
        return false
    }

    /// Пометка «запас яркости 1.0» (SDR) — `CIToneMapHeadroom` 1 → 1 ничего не меняет в значениях.
    static func markedSDR(_ image: CIImage) -> CIImage {
        guard #available(iOS 18, macOS 15, *) else { return image }
        return image.applyingFilter("CIToneMapHeadroom", parameters: ["inputSourceHeadroom": 1, "inputTargetHeadroom": 1])
    }

    /// HDR-кадр (линейные значения до `contentHeadroom`, у HLG iPhone ≈ 4.9) → SDR 0…1.
    /// iOS 18 / macOS 15: `CIToneMapHeadroom` (тональная компрессия светов). На iOS 17 не вызывается:
    /// там композиция объявлена Rec.709 и HDR переводит AVFoundation (экспорт может отличаться от превью).
    static func toneMappedToSDR(_ image: CIImage) -> CIImage {
        if #available(iOS 18, macOS 15, *) {
            let headroom = image.contentHeadroom
            if headroom > 1 {
                return image.applyingFilter("CIToneMapHeadroom", parameters: [
                    "inputSourceHeadroom": headroom, "inputTargetHeadroom": 1,
                ])
            }
        }
        return image
    }

    /// Кадр в охвате результата (Rec.709, 0…1). HDR (HLG, Dolby Vision) AVFoundation уже переводит в SDR
    /// по яркости, потому что композиция объявлена Rec.709; но цвета Rec.2020 за пределами Rec.709 остаются
    /// (отрицательные каналы). Анализ видит кадр уже в Rec.709, поэтому и `Pipeline` должен получать его же —
    /// иначе вуаль и усиления из анализа применяются к другим значениям (синяя вода iPhone уходила в сиреневый).
    /// Для Rec.709-источников ничего не меняет.
    static func clampedToOutputGamut(_ image: CIImage) -> CIImage {
        image.matchedFromWorkingSpace(to: rec709Linear)!
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
            .matchedToWorkingSpace(from: rec709Linear)!
    }

    static let rec709Linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// Уменьшение кадра: в 2 раза и меньше — аффинное, сильнее — Lanczos (без алиасинга).
    static func scaled(_ image: CIImage, by scale: Double) -> CIImage {
        guard scale < 0.5 else {
            return image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let filter = CIFilter(name: "CILanczosScaleTransform")!
        filter.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(scale, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        let size = CGSize(width: (image.extent.width * scale).rounded(), height: (image.extent.height * scale).rounded())
        return filter.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
    }
}

public enum VideoError: Error, Sendable {
    case noVideoTrack
    case readerFailed(String)
    case writerFailed(String)
}
