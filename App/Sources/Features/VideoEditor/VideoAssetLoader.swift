@preconcurrency import AVFoundation
import Foundation
import os
import Photos

enum VideoLoadError: LocalizedError {
    case notFound
    case unavailable

    var errorDescription: String? {
        switch self {
        case .notFound: String(localized: "editor.error.notFound")
        case .unavailable: String(localized: "editor.error.videoUnavailable")
        }
    }
}

/// Видео из «Фото» по `localIdentifier` без копирования файла. Ролик из iCloud загружается
/// (`isNetworkAccessAllowed`) с процентами; отмена задачи отменяет запрос PhotoKit.
enum VideoAssetLoader {
    struct Loaded: @unchecked Sendable {
        let asset: AVAsset
        /// Дата изменения ассета — часть ключа кэша анализа.
        let modified: Date?
    }

    static func load(assetID: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Loaded {
        if let example = ExampleMedia(assetID: assetID) {
            guard let url = example.url else { throw VideoLoadError.notFound }
            return Loaded(asset: AVURLAsset(url: url), modified: example.modified)
        }
        guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject,
              phAsset.mediaType == .video else { throw VideoLoadError.notFound }
        let modified = phAsset.modificationDate
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = progressHandler(progress)
        let request = RequestBox()
        let asset: AVAsset = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let id = PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options,
                                                                 resultHandler: resultHandler(continuation))
                request.set(id)
            }
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        return Loaded(asset: asset, modified: modified)
    }

    /// Обработчики PhotoKit вызываются на его очередях: замыкания создаются вне `@MainActor`.
    private nonisolated static func progressHandler(_ progress: @escaping @Sendable (Double) -> Void) -> PHAssetVideoProgressHandler {
        { value, _, _, _ in progress(value) }
    }

    private nonisolated static func resultHandler(
        _ continuation: CheckedContinuation<AVAsset, Error>
    ) -> @Sendable (AVAsset?, AVAudioMix?, [AnyHashable: Any]?) -> Void {
        { asset, _, info in
            if (info?[PHImageCancelledKey] as? Bool) == true {
                continuation.resume(throwing: CancellationError())
            } else if let asset {
                continuation.resume(returning: asset)
            } else {
                continuation.resume(throwing: VideoLoadError.unavailable)
            }
        }
    }

    /// Идентификатор запроса PhotoKit для отмены из обработчика отмены задачи.
    private final class RequestBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var id: PHImageRequestID?
        private var cancelled = false

        func set(_ id: PHImageRequestID) {
            let cancelNow = lock.withLock {
                self.id = id
                return cancelled
            }
            if cancelNow { PHImageManager.default().cancelImageRequest(id) }
        }

        func cancel() {
            let id = lock.withLock {
                cancelled = true
                return self.id
            }
            if let id { PHImageManager.default().cancelImageRequest(id) }
        }
    }
}
