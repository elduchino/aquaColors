@preconcurrency import AVFoundation
import AquaEngine
import CoreImage
import Foundation
import Observation
import UIKit

/// Примеры S15 / «Try an example» (Q3): одно фото и один ролик в бандле (`App/Resources/Examples/`).
/// Открываются в обычных редакторах по особому идентификатору вместо `PHAsset.localIdentifier`:
/// загрузчики берут файл из бандла, сессия хранится только в памяти (в медиатеке и в базе её нет),
/// экспорт у Free — с одним знаком (D3), Edit Existing недоступен.
enum ExampleMedia: String, CaseIterable, Sendable {
    case photo = "example:photo"
    case video = "example:video"

    var assetID: String { rawValue }

    init?(assetID: String) {
        self.init(rawValue: assetID)
    }

    static func isExample(_ assetID: String) -> Bool { ExampleMedia(assetID: assetID) != nil }

    var url: URL? {
        switch self {
        case .photo: Bundle.main.url(forResource: "ExamplePhoto", withExtension: "jpg")
        case .video: Bundle.main.url(forResource: "ExampleVideo", withExtension: "mp4")
        }
    }

    /// Имя файла результата: «Example-corrected.jpg».
    var filename: String {
        switch self {
        case .photo: "Example.jpg"
        case .video: "Example.mp4"
        }
    }

    var route: MediaRoute {
        switch self {
        case .photo: .photo(assetID)
        case .video: .video(assetID)
        }
    }

    /// Дата изменения файла в бандле — часть ключа кэша анализа (новая версия примера — новый анализ).
    var modified: Date? {
        guard let url else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// Картинки S17 и онбординга S02 — рендер примеров тем же движком (`Analyzer` + `Pipeline`), без отдельных ассетов.
/// Считаются один раз на сборку (дальше читаются из `ExampleArtCache`), за запуск загружаются один раз в фоне и
/// держатся в памяти (≈ 1–2 МБ).
@MainActor
@Observable
final class ExampleArt {
    static let shared = ExampleArt()

    /// Фото-пример «до / после» одной картинкой (S14-подобные миниатюры).
    private(set) var photoSplit: UIImage?
    /// Фото-пример отдельно «до» и «после» — для `SplitPicture` с движением линии (S17 / S04, слайд 1).
    private(set) var photoOriginal: UIImage?
    private(set) var photoResult: UIImage?
    /// Кадр видео-примера «до / после» (слайд 2: split с ползунком рисует экран).
    private(set) var videoSplit: UIImage?
    /// Три стартовых пресета на одном кадре (слайд 3), по порядку `StarterPresets.all`.
    private(set) var presetThumbnails: [UIImage] = []

    @ObservationIgnored private var task: Task<Void, Never>?

    nonisolated static let maxSide: CGFloat = 1000

    /// Повторный вызов не считает заново. Экран, которому картинка нужна сейчас, поднимает приоритет
    /// уже идущей фоновой подготовки, дожидаясь её.
    func prepare(priority: TaskPriority = .userInitiated) {
        if let task {
            if priority == .userInitiated { Task(priority: priority) { await task.value } }
            return
        }
        task = Task(priority: priority) { await load(priority: priority) }
    }

    private func load(priority: TaskPriority) async {
        let cache = ExampleArtCache.standard
        let count = StarterPresets.all.count
        if let art = await Task.detached(priority: priority, operation: { cache.load(thumbCount: count) }).value {
            photoSplit = art.split
            photoOriginal = art.original
            photoResult = art.result
            presetThumbnails = art.thumbs
            videoSplit = art.videoSplit
            return
        }
        if let url = ExampleMedia.photo.url {
            let art = await Task.detached(priority: priority) { Self.renderPhoto(url) }.value
            photoSplit = art.split
            photoOriginal = art.original
            photoResult = art.result
            presetThumbnails = art.thumbs
        }
        if let url = ExampleMedia.video.url {
            videoSplit = await Self.renderVideoFrame(url, priority: priority)
        }
        // В кэш — только полный набор: неудачный рендер не должен запомниться.
        if let split = photoSplit, let original = photoOriginal, let result = photoResult, let videoSplit,
           presetThumbnails.count == count {
            let art = ExampleArtCache.Art(split: split, original: original, result: result, videoSplit: videoSplit,
                                          thumbs: presetThumbnails)
            await Task.detached(priority: .utility) { cache.save(art) }.value
        }
    }

    private struct PhotoArt: Sendable {
        var split: UIImage?
        var original: UIImage?
        var result: UIImage?
        var thumbs: [UIImage] = []
    }

    private nonisolated static func uiImage(_ image: CIImage, extent: CGRect) -> UIImage? {
        guard let cg = RenderContext.shared.createCGImage(image, from: extent, format: .RGBA8,
                                                          colorSpace: RenderContext.displayP3) else { return nil }
        return UIImage(cgImage: cg)
    }

    private nonisolated static func renderPhoto(_ url: URL) -> PhotoArt {
        guard let source = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return PhotoArt() }
        let image = scaled(source, maxSide: maxSide)
        let wand = Analyzer().analyze(image)
        let result = Pipeline().apply(wand.params, analysis: wand.analysis, to: image).cropped(to: image.extent)
        let split = SplitThumbnail.make(original: image, result: result, maxSide: maxSide)
        let small = scaled(image, maxSide: 400)
        let thumbs = StarterPresets.all.compactMap { preset -> UIImage? in
            let output = Pipeline().apply(preset.params, analysis: wand.analysis, to: small).cropped(to: small.extent)
            guard let cg = RenderContext.shared.createCGImage(output, from: small.extent, format: .RGBA8,
                                                              colorSpace: RenderContext.displayP3) else { return nil }
            return UIImage(cgImage: cg)
        }
        return PhotoArt(split: split, original: uiImage(image, extent: image.extent),
                        result: uiImage(result, extent: image.extent), thumbs: thumbs)
    }

    private static func renderVideoFrame(_ url: URL, priority: TaskPriority) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        guard let (cgImage, _) = try? await generator.image(at: CMTime(seconds: 3, preferredTimescale: 600)) else { return nil }
        return await Task.detached(priority: priority) {
            let image = CIImage(cgImage: cgImage)
            let wand = Analyzer().analyze(image)
            let result = Pipeline().apply(wand.params, analysis: wand.analysis, to: image).cropped(to: image.extent)
            return SplitThumbnail.make(original: image, result: result, maxSide: maxSide)
        }.value
    }

    private nonisolated static func scaled(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let extent = image.extent
        let scale = min(1, maxSide / max(extent.width, extent.height))
        let moved = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        return moved.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }
}
