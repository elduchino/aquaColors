import AquaEngine
import AquaVideo
import CoreImage
import Foundation
import os

/// Общий `CIContext` процесса (этап 2: новый контекст заново компилирует Metal-ядра). Фото и видео
/// рендерят одним контекстом.
enum RenderContext {
    static var shared: CIContext { VideoCompositionFactory.context }
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
    static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
}

/// Превью редактора фото: копия кадра под размер экрана (растр half-float, декодируется один раз),
/// по запросу — детальная копия до 4096 px для зума; результат `Pipeline` строится на своей очереди
/// (LUT 48³ считается на CPU), последний запрос заменяет непосчитанные — ползунок не копит очередь.
/// Полный размер рендерится только при экспорте (этап 5).
final class PhotoRenderer: @unchecked Sendable {
    struct Frame {
        let original: CIImage
        let result: CIImage
        /// Параметры результата (для детальной копии строится тот же `Pipeline`, LUT — из кэша).
        let params: Params
        let analysis: Analysis
    }

    /// Предел детальной копии (12 МП = 4032 px — без уменьшения).
    static let detailLongSide: CGFloat = 4096

    let photo: LoadedPhoto
    private let queue = DispatchQueue(label: "photo.render", qos: .userInteractive)
    private let lock = NSLock()
    private var preview: CIImage?
    private var detail: CIImage?
    private var isBuildingDetail = false
    private var frame: Frame?
    private var pending: (Params, Analysis, UInt64)?
    private var isBusy = false
    /// Замеры (мс): последнее построение результата (LUT + граф).
    private(set) var lastBuildMilliseconds = 0.0

    static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "editor")

    init(photo: LoadedPhoto) {
        self.photo = photo
    }

    /// Растр превью: кадр, вписанный в `fitPixels` (не больше оригинала). Блокирует — вызывать не на главном потоке.
    func preparePreview(fitPixels: CGSize) {
        let size = photo.pixelSize
        let scale = min(1, min(fitPixels.width / size.width, fitPixels.height / size.height))
        let image = Self.rasterized(photo.image, scale: scale, format: .RGBAh, colorSpace: RenderContext.linearP3)
        lock.withLock {
            preview = image
            frame = Frame(original: image, result: image, params: Params(), analysis: .identity)
        }
    }

    var previewSize: CGSize? { lock.withLock { preview?.extent.size } }

    func currentFrame() -> Frame? { lock.withLock { frame } }

    /// Детальная копия (зум ближе вписанного). `nil`, пока строится; `ready` вызывается после построения.
    func detailOriginal(ready: @escaping @Sendable () -> Void) -> CIImage? {
        let start: Bool = lock.withLock {
            if detail != nil || isBuildingDetail { return false }
            isBuildingDetail = true
            return true
        }
        if start {
            queue.async { [self] in
                let longSide = max(photo.pixelSize.width, photo.pixelSize.height)
                let image = Self.rasterized(photo.image, scale: min(1, Self.detailLongSide / longSide),
                                            format: .RGBA8, colorSpace: RenderContext.displayP3)
                lock.withLock {
                    detail = image
                    isBuildingDetail = false
                }
                ready()
            }
        }
        return lock.withLock { detail }
    }

    /// Новое состояние правок. `rendered` вызывается на очереди рендера, когда кадр готов.
    func request(params: Params, analysis: Analysis, token: UInt64, rendered: @escaping @Sendable (UInt64) -> Void) {
        let start: Bool = lock.withLock {
            pending = (params, analysis, token)
            if isBusy { return false }
            isBusy = true
            return true
        }
        guard start else { return }
        queue.async { [self] in
            while true {
                let job: (Params, Analysis, UInt64)? = lock.withLock {
                    let job = pending
                    pending = nil
                    if job == nil { isBusy = false }
                    return job
                }
                guard let (params, analysis, token) = job, let source = lock.withLock({ preview }) else { return }
                let started = ProcessInfo.processInfo.systemUptime
                let result = Pipeline().apply(params, analysis: analysis, to: source)
                let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1000
                lock.withLock {
                    frame = Frame(original: source, result: result, params: params, analysis: analysis)
                    lastBuildMilliseconds = elapsed
                }
                rendered(token)
            }
        }
    }

    /// Кадр, уменьшенный в `scale` раз и записанный в растр (декодирование файла — один раз).
    static func rasterized(_ image: CIImage, scale: CGFloat, format: CIFormat, colorSpace: CGColorSpace) -> CIImage {
        var input = image
        if scale < 1 {
            input = image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        }
        let rect = CGRect(x: 0, y: 0, width: max(1, (image.extent.width * scale).rounded()),
                          height: max(1, (image.extent.height * scale).rounded()))
        guard let cgImage = RenderContext.shared.createCGImage(input, from: rect, format: format, colorSpace: colorSpace) else {
            return input.cropped(to: rect)
        }
        return CIImage(cgImage: cgImage)
    }
}
