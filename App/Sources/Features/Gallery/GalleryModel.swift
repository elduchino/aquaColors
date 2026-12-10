import Observation
import Photos
import UIKit

/// Файл, открываемый из галереи.
enum MediaRoute: Hashable {
    case photo(String)
    case video(String)
    /// Очередь пачки S12.
    case batch(UUID)
}

/// Модель S06: выборка PhotoKit (по индексам, без копирования в массив), наблюдатель изменений,
/// упреждающий кэш миниатюр, плотность сетки и режим выбора.
@MainActor
@Observable
final class GalleryModel {
    /// Число файлов в выборке. Сетка строится по индексам: `asset(at:)` берёт ассет из `PHFetchResult` (O(1)).
    private(set) var count = 0
    /// Меняется при каждом изменении библиотеки — ячейки перечитывают ассет по индексу.
    private(set) var revision = 0
    private(set) var isLoaded = false
    var density: GridDensity {
        didSet {
            density.store(in: defaults)
            resetCache()
        }
    }
    var selection = GallerySelection()

    @ObservationIgnored private var fetchResult: PHFetchResult<PHAsset>?
    @ObservationIgnored let imageManager = PHCachingImageManager()
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private var cachedRange: Range<Int> = 0..<0
    @ObservationIgnored private(set) var thumbnailSize = CGSize(width: 200, height: 200)
    @ObservationIgnored private let defaults: UserDefaults

    /// Сколько ячеек держать в упреждающем кэше по обе стороны от видимой.
    static let cacheWindow = 60

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        density = GridDensity.stored(in: defaults)
        imageManager.allowsCachingHighQualityImages = false
    }

    // MARK: Выборка

    /// Фото и видео, новые сверху. `PHFetchResult` ленивый: на тысячах файлов быстрый.
    func load() {
        LaunchMetrics.mark("gallery.load")
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let result = PHAsset.fetchAssets(with: options)
        fetchResult = result
        count = result.count
        revision += 1
        isLoaded = true
        resetCache()
        LaunchMetrics.mark("gallery.fetched \(result.count)")
        if observer == nil {
            let observer = LibraryObserver(onChange: Self.changeHandler(model: self))
            PHPhotoLibrary.shared().register(observer)
            self.observer = observer
        }
    }

    func asset(at index: Int) -> PHAsset? {
        guard let fetchResult, index >= 0, index < fetchResult.count else { return nil }
        return fetchResult.object(at: index)
    }

    func route(for asset: PHAsset) -> MediaRoute {
        asset.mediaType == .video ? .video(asset.localIdentifier) : .photo(asset.localIdentifier)
    }

    /// Изменения библиотеки приходят на очереди PhotoKit: замыкание создаётся вне `@MainActor`
    /// и переходит на главный поток само (иначе Swift 6 падает на проверке очереди).
    private nonisolated static func changeHandler(model: GalleryModel) -> @Sendable (ChangeBox) -> Void {
        { [weak model] box in
            Task { @MainActor in model?.apply(box.change) }
        }
    }

    private func apply(_ change: PHChange) {
        guard let fetchResult, let details = change.changeDetails(for: fetchResult) else { return }
        let updated = details.fetchResultAfterChanges
        self.fetchResult = updated
        count = updated.count
        revision += 1
        if selection.isActive {
            let found = PHAsset.fetchAssets(withLocalIdentifiers: selection.ids, options: nil)
            var existing = Set<String>()
            found.enumerateObjects { asset, _, _ in existing.insert(asset.localIdentifier) }
            selection.retain(existing)
        }
        resetCache()
    }

    // MARK: Миниатюры

    /// Размер ячейки в пикселях (для запроса миниатюр и кэша).
    func setCellSide(_ points: CGFloat, scale: CGFloat) {
        let side = (points * scale).rounded()
        let size = CGSize(width: side, height: side)
        guard size != thumbnailSize, side > 0 else { return }
        thumbnailSize = size
        resetCache()
    }

    /// Ячейка появилась на экране: сдвинуть окно упреждающего кэша, если она близко к его краю.
    func cellAppeared(_ index: Int) {
        guard let fetchResult else { return }
        let margin = Self.cacheWindow / 3
        if cachedRange.contains(index), index - cachedRange.lowerBound > margin, cachedRange.upperBound - index > margin {
            return
        }
        let lower = max(0, index - Self.cacheWindow), upper = min(fetchResult.count, index + Self.cacheWindow)
        let newRange = lower..<upper
        let added = Set(newRange).subtracting(cachedRange).sorted()
        let removed = Set(cachedRange).subtracting(newRange).filter { $0 < fetchResult.count }.sorted()
        cachedRange = newRange
        let options = Self.thumbnailOptions
        if !removed.isEmpty {
            imageManager.stopCachingImages(for: fetchResult.objects(at: IndexSet(removed)), targetSize: thumbnailSize,
                                           contentMode: .aspectFill, options: options)
        }
        if !added.isEmpty {
            imageManager.startCachingImages(for: fetchResult.objects(at: IndexSet(added)), targetSize: thumbnailSize,
                                            contentMode: .aspectFill, options: options)
        }
    }

    private func resetCache() {
        imageManager.stopCachingImagesForAllAssets()
        cachedRange = 0..<0
    }

    static var thumbnailOptions: PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return options
    }

    /// Миниатюра в оригинальных цветах: сначала быстрая (из кэша), затем точная. Поток завершается,
    /// когда пришла окончательная; отмена задачи ячейки отменяет запрос.
    func thumbnails(for asset: PHAsset) -> AsyncStream<UIImage> {
        let manager = imageManager
        let size = thumbnailSize
        return AsyncStream { continuation in
            let id = manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill,
                                          options: Self.thumbnailOptions,
                                          resultHandler: Self.thumbnailHandler(continuation))
            continuation.onTermination = { _ in manager.cancelImageRequest(id) }
        }
    }

    private nonisolated static func thumbnailHandler(
        _ continuation: AsyncStream<UIImage>.Continuation
    ) -> @Sendable (UIImage?, [AnyHashable: Any]?) -> Void {
        { image, info in
            if let image { continuation.yield(image) }
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if !degraded || cancelled || info?[PHImageErrorKey] != nil { continuation.finish() }
        }
    }

    // MARK: Выбор

    /// Тап по ячейке: в режиме выбора — отметка, иначе — открыть файл.
    func tap(_ asset: PHAsset) -> MediaRoute? {
        if selection.isActive {
            selection.toggle(asset.localIdentifier)
            return nil
        }
        return route(for: asset)
    }

    func longPress(_ asset: PHAsset) {
        selection.begin(with: asset.localIdentifier)
    }

    /// Выбранные файлы для пачки (в порядке отметок): фото и видео. Пропавшие из библиотеки не попадают.
    func selectedBatchItems() -> [BatchJob.Item] {
        let ids = selection.ids
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        return ids.compactMap { id in byID[id].map { BatchJob.Item(assetID: id, isVideo: $0.mediaType == .video) } }
    }

    /// «Edit Selected Photos» при одном выбранном файле.
    func routeForSingleSelection() -> MediaRoute? {
        guard selection.count == 1, let id = selection.ids.first,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        return route(for: asset)
    }
}

/// `PHChange` не помечен `Sendable`; переносится на главный поток без изменений.
struct ChangeBox: @unchecked Sendable {
    let change: PHChange
}

/// Наблюдатель библиотеки. PhotoKit вызывает его на своей очереди.
final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    let onChange: @Sendable (ChangeBox) -> Void

    init(onChange: @escaping @Sendable (ChangeBox) -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange(ChangeBox(change: changeInstance))
    }
}
