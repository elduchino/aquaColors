@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import Foundation
import Observation
import UIKit

/// Что экспортировать из редактора: загруженное фото с правками или ролик с состоянием рендера (копия для экспорта:
/// параметры, таймлайн, знак).
enum ExportPayload {
    case photo(LoadedPhoto, EditState)
    case video(AVAsset, VideoRenderState)
}

/// Поток экспорта одного файла из редактора (поток A): S13 → прогресс → S14 или ошибка; Share без сохранения.
/// Листы показываются по очереди: следующий — после того, как закрылся предыдущий (`sheetDismissed`).
@MainActor
@Observable
final class ExportCoordinator {
    enum Sheet: String, Identifiable {
        /// S13: куда, формат и качество / разрешение, оценка размера, знак, метаданные; Save, Share…, Cancel.
        case options
        /// S14 «Готово».
        case done
        /// Ошибка сохранения: причина, Retry, Open Settings.
        case failure
        /// Системный шаринг файла(ов).
        case share

        var id: String { rawValue }
    }

    enum Action {
        case save
        case share
    }

    let media: EditorMedia
    let assetID: String
    var sheet: Sheet?
    /// Полноэкранный прогресс (видео).
    var showsProgress = false
    var paywall: PaywallRequest?
    /// Edit Existing (D19): подтверждение перед каждой правкой оригинала.
    var confirmsEditExisting = false

    var photoSettings: PhotoExportSettings {
        didSet { if photoSettings != oldValue { updatePhotoEstimate() } }
    }
    /// Куда сохранить фото: новая копия или правка оригинала (только если в S16 выбрано Edit Existing).
    var destination: PhotoSaveMode
    var resolution: VideoResolution
    var videoQuality: VideoQuality
    private(set) var photoEstimate: Int64?
    private(set) var videoFacts: VideoFacts?
    /// Идёт рендер фото (индикатор на кнопке).
    private(set) var isWorking = false
    private(set) var progress = 0.0
    private(set) var fileName = ""
    private(set) var failure: ExportFailure?
    private(set) var thumbnail: UIImage?
    private(set) var shareURLs: [URL] = []
    /// Превью знака на S13 (Free): текущий кадр результата со знаком.
    private(set) var watermarkPreview: UIImage?

    @ObservationIgnored private let payload: () -> ExportPayload?
    @ObservationIgnored private let makeThumbnail: () async -> UIImage?
    @ObservationIgnored private let onSaved: () -> Void
    @ObservationIgnored private let onEditAnother: () -> Void
    @ObservationIgnored private let pro: ProAccess
    @ObservationIgnored private var pending: Sheet?
    @ObservationIgnored private var pendingProgress = false
    @ObservationIgnored private var leaveAfterDismiss = false
    @ObservationIgnored private var lastAction: Action = .save
    private var task: Task<Void, Never>?
    @ObservationIgnored private var estimateSample: CGImage?
    @ObservationIgnored private var estimateTask: Task<Void, Never>?
    @ObservationIgnored private var folders: [URL] = []

    @ObservationIgnored private let onOriginalReplaced: () -> Void
    /// Правка оригинала разрешена настройкой S16 (и это фото из медиатеки, не пример).
    let offersEditExisting: Bool
    /// Последнее сохранение изменило оригинал (S14: «Original updated»).
    private(set) var replacedOriginal = false

    init(
        media: EditorMedia, assetID: String, pro: ProAccess = .shared, settings: AppSettings = .shared,
        payload: @escaping () -> ExportPayload?, thumbnail: @escaping () async -> UIImage?,
        onSaved: @escaping () -> Void, onOriginalReplaced: @escaping () -> Void = {}, onEditAnother: @escaping () -> Void
    ) {
        self.media = media
        self.assetID = assetID
        self.pro = pro
        self.onOriginalReplaced = onOriginalReplaced
        // Значения S13 по умолчанию — из настроек S16.
        photoSettings = settings.photoExportSettings
        resolution = settings.videoResolution
        videoQuality = settings.videoQuality
        offersEditExisting = media == .photo && !ExampleMedia.isExample(assetID) && settings.photoSaveMode == .editExisting
        destination = offersEditExisting ? .editExisting : .saveNew
        self.payload = payload
        makeThumbnail = thumbnail
        self.onSaved = onSaved
        self.onEditAnother = onEditAnother
    }

    var isFree: Bool { !pro.isPro }
    var photoFormats: [PhotoExportFormat] { PhotoExportFormat.available }
    var resolutions: [VideoResolution] { videoFacts.map { VideoResolution.options(shortSide: $0.shortSide) } ?? [.original] }
    var isBusy: Bool { isWorking || showsProgress || task != nil }

    var estimateText: String? {
        switch media {
        case .photo: photoEstimate.map(FileSizeText.approximate)
        case .video: videoFacts.map { FileSizeText.approximate($0.estimatedBytes(resolution, factor: videoQuality.bitrateFactor)) }
        }
    }

    // MARK: Вход

    /// Иконка экспорта в шапке редактора. Видео у Free — сначала paywall (ТЗ, S13); после покупки S13 открывается сам.
    func begin() {
        let action: ProAction = media == .video ? .exportVideo : .exportPhoto
        paywall = pro.gate(action) { [weak self] in self?.showOptions() }
    }

    private func showOptions() {
        failure = nil
        sheet = .options
        prepareOptions()
    }

    private func prepareOptions() {
        estimateTask?.cancel()
        switch payload() {
        case .photo(let photo, let edit)?:
            let watermark = pro.watermark
            photoEstimate = nil
            estimateTask = Task { [weak self] in
                let sample = await Task.detached(priority: .userInitiated) {
                    PhotoExporter.estimateSample(photo, params: edit.params, analysis: edit.analysis, watermark: watermark)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.estimateSample = sample
                self.watermarkPreview = watermark != nil ? sample.map { UIImage(cgImage: $0) } : nil
                self.updatePhotoEstimate()
            }
        case .video(let asset, _)?:
            estimateTask = Task { [weak self] in
                let facts = try? await VideoFacts.load(asset)
                guard let self, !Task.isCancelled else { return }
                self.videoFacts = facts
                if let facts, !VideoResolution.options(shortSide: facts.shortSide).contains(self.resolution) {
                    self.resolution = .original
                }
            }
        case nil:
            break
        }
    }

    private func updatePhotoEstimate() {
        guard let sample = estimateSample, case .photo(let photo, _)? = payload() else { return }
        let settings = photoSettings
        let size = photo.pixelSize
        Task { [weak self] in
            let bytes = await Task.detached(priority: .userInitiated) {
                PhotoExporter.estimatedBytes(sample: sample, fullSize: size, settings: settings)
            }.value
            guard let self, self.photoSettings == settings else { return }
            self.photoEstimate = bytes
        }
    }

    // MARK: Save / Share

    func save() {
        if media == .photo, destination == .editExisting {
            confirmsEditExisting = true
        } else {
            start(.save)
        }
    }

    /// Подтверждение Edit Existing → сохранение в оригинал.
    func confirmEditExisting() {
        confirmsEditExisting = false
        start(.save)
    }
    func share() { start(.share) }

    func retry() {
        failure = nil
        if media == .video {
            sheet = nil
            pending = nil
            pendingProgress = true
            // Лист ошибки закрывается — прогресс появится после него.
            run(lastAction)
        } else {
            sheet = .options
            start(lastAction)
        }
    }

    private func start(_ action: Action) {
        guard task == nil else { return }
        lastAction = action
        if action == .save, let failure = MediaSaver.accessFailure() {
            fail(failure)
            return
        }
        if media == .video {
            // Полноэкранный прогресс — после закрытия S13.
            pendingProgress = true
            sheet = nil
        } else {
            isWorking = true
        }
        run(action)
    }

    private func run(_ action: Action) {
        guard let payload = payload() else { return }
        progress = 0
        let info = MediaSaver.sourceInfo(assetID: assetID)
        var photoSettings = photoSettings
        let resolution = resolution, facts = videoFacts, quality = videoQuality
        let replaceOriginal = action == .save && media == .photo && destination == .editExisting
        // Правка оригинала (`PHContentEditingOutput`) — JPEG.
        if replaceOriginal { photoSettings.format = .jpeg }
        let watermark = pro.watermark
        task = Task { [weak self] in
            do {
                let folder = try ExportFiles.makeFolder()
                self?.folders.append(folder)
                let url: URL
                switch payload {
                case .photo(let photo, let edit) where replaceOriginal:
                    url = folder.appendingPathComponent("Edit.jpg")
                    self?.fileName = info.filename ?? ""
                    try await MediaExport.writePhoto(photo, params: edit.params, analysis: edit.analysis, watermark: watermark,
                                                     settings: photoSettings, to: url)
                    try Task.checkCancellation()
                    try await MediaSaver.replaceOriginal(assetID: self?.assetID ?? "", renderedJPEG: url, params: edit.params)
                    await self?.finished(.save, url: url, replaced: true)
                    return
                case .photo(let photo, let edit):
                    let name = ExportFiles.outputName(source: info.filename, fallback: "Photo", fileExtension: photoSettings.format.fileExtension)
                    url = folder.appendingPathComponent(name)
                    self?.fileName = name
                    try await MediaExport.writePhoto(photo, params: edit.params, analysis: edit.analysis, watermark: watermark,
                                                     settings: photoSettings, to: url)
                case .video(let asset, let state):
                    let loadedFacts: VideoFacts
                    if let facts { loadedFacts = facts } else { loadedFacts = try await VideoFacts.load(asset) }
                    if let free = ExportFiles.availableCapacity(),
                       free < loadedFacts.estimatedBytes(resolution, factor: quality.bitrateFactor) * 12 / 10 {
                        throw ExportFailure.noSpace
                    }
                    let name = ExportFiles.outputName(source: info.filename, fallback: "Video", fileExtension: MediaExport.videoExtension(for: asset))
                    url = folder.appendingPathComponent(name)
                    self?.fileName = name
                    try await MediaExport.writeVideo(asset: asset, state: state, resolution: resolution,
                                                     bitrateFactor: quality.bitrateFactor, facts: loadedFacts, to: url,
                                                     progress: Self.progressHandler(WeakRef(self)))
                }
                try Task.checkCancellation()
                if action == .save {
                    try await MediaSaver.save(file: url, isVideo: self?.media == .video, source: info)
                }
                await self?.finished(action, url: url)
            } catch is CancellationError {
                self?.cancelled()
            } catch {
                self?.fail(ExportFailure.from(error))
            }
        }
    }

    private nonisolated static func progressHandler(_ ref: WeakRef<ExportCoordinator>) -> @Sendable (Double) -> Void {
        { value in Task { @MainActor in ref.value?.progress = value } }
    }

    private func finished(_ action: Action, url: URL, replaced: Bool = false) async {
        task = nil
        progress = 1
        replacedOriginal = replaced
        switch action {
        case .save:
            if replaced { onOriginalReplaced() } else { onSaved() }
            thumbnail = await makeThumbnail()
            isWorking = false
            transition(to: .done)
        case .share:
            isWorking = false
            shareURLs = [url]
            transition(to: .share)
        }
    }

    private func fail(_ failure: ExportFailure) {
        task = nil
        isWorking = false
        self.failure = failure
        removeFolders()
        transition(to: .failure)
    }

    private func cancelled() {
        task = nil
        isWorking = false
        showsProgress = false
        pendingProgress = false
        removeFolders()
    }

    /// Следующий лист: если что-то показано — после закрытия.
    private func transition(to next: Sheet) {
        if showsProgress {
            pending = next
            showsProgress = false
        } else if sheet != nil || pendingProgress {
            pendingProgress = false
            pending = next
            sheet = nil
        } else {
            sheet = next
        }
    }

    /// Cancel на полноэкранном прогрессе (видео): экспорт останавливается, файлов не остаётся.
    func cancelExport() {
        task?.cancel()
        showsProgress = false
    }

    // MARK: Закрытие листов

    func sheetDismissed() {
        if pendingProgress, task != nil {
            pendingProgress = false
            showsProgress = true
            return
        }
        if let next = pending {
            pending = nil
            sheet = next
            return
        }
        if leaveAfterDismiss {
            leaveAfterDismiss = false
            cleanup()
            onEditAnother()
            return
        }
        cleanup()
    }

    func progressDismissed() {
        if let next = pending {
            pending = nil
            sheet = next
        } else {
            cleanup()
        }
    }

    /// S14 → Share: файл уже сохранён, шарится он же.
    func shareSaved() {
        guard let folder = folders.last,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              !files.isEmpty else { return }
        shareURLs = files
        pending = .share
        sheet = nil
    }

    /// S14 → Edit another: назад в галерею (сессия уже сохранена — без вопроса D12).
    func editAnother() {
        leaveAfterDismiss = true
        sheet = nil
    }

    /// «Remove the watermark» (S13 / S14). После покупки: в S13 превью и оценка пересчитываются без знака,
    /// из S14 — снова S13, чтобы сохранить копию без знака (поток C).
    func showWatermarkPaywall() {
        let fromDone = sheet == .done
        paywall = pro.gate(.removeWatermark) { [weak self] in
            guard let self else { return }
            if fromDone {
                self.pending = .options
                self.sheet = nil
                self.prepareOptions()
            } else {
                self.prepareOptions()
            }
        }
    }

    /// Всё закрыто: временные файлы удаляются.
    private func cleanup() {
        guard sheet == nil, pending == nil, !showsProgress, task == nil else { return }
        shareURLs = []
        removeFolders()
    }

    private func removeFolders() {
        ExportFiles.remove(folders)
        folders = []
    }
}
