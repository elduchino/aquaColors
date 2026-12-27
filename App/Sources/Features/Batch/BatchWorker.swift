@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import Foundation
import Photos

/// Работа над одним файлом пачки. В приложении — `PhotoKitBatchWorker`, в тестах — подделка.
@MainActor
protocol BatchWorker: AnyObject {
    /// Фаза 1: анализ (Magic Wand или пресет поверх анализа) → правки файла. Сессия файла сохраняется.
    func analyze(_ item: BatchJob.Item, choice: BatchJob.Choice, progress: @escaping @Sendable (Double) -> Void) async throws -> BatchJob.Item
    /// Фаза 2: рендер во временную папку и сохранение новой копией в «Фото». Возвращает имя файла результата.
    func export(_ item: BatchJob.Item, job: BatchJob, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String
}

/// Настоящий исполнитель: PhotoKit, `Analyzer`/`VideoAnalyzer`, `MediaExport`, `MediaSaver`.
/// Каждый файл загружается заново и не держится после обработки (память не растёт от файла к файлу).
@MainActor
final class PhotoKitBatchWorker: BatchWorker {
    private let sessions: EditSessionStore
    private let cache: TimelineCache
    private let pro: ProAccess

    init(sessions: EditSessionStore, cache: TimelineCache = .shared, pro: ProAccess = .shared) {
        self.sessions = sessions
        self.cache = cache
        self.pro = pro
    }

    func analyze(_ item: BatchJob.Item, choice: BatchJob.Choice, progress: @escaping @Sendable (Double) -> Void) async throws -> BatchJob.Item {
        var item = item
        var edit: EditState
        if item.isVideo {
            let loaded = try await VideoAssetLoader.load(assetID: item.assetID, progress: Self.scaled(progress, 0, 0.1))
            // Лимит MVP (10 минут, 4K) — пропуск с причиной до анализа.
            let facts = try await VideoFacts.load(loaded.asset)
            if VideoLimits.check(duration: facts.duration, width: facts.width, height: facts.height) != nil {
                throw ExportFailure.videoLimit
            }
            let key = TimelineCache.Key(assetID: item.assetID, modified: loaded.modified)
            let timeline: VideoTimeline
            if let cached = cache.timeline(for: key) {
                timeline = cached
            } else {
                timeline = try await VideoAnalyzer().analyze(asset: loaded.asset, progress: Self.scaled(progress, 0.1, 0.9))
                let cache = cache
                await Task.detached(priority: .utility) { cache.store(timeline, for: key) }.value
            }
            item.video = facts
            edit = EditState(analysis: .identity, autoParams: timeline.params)
            edit.timelineKey = key.id
        } else {
            let photo = try await PhotoLoader.load(assetID: item.assetID, preference: AppSettings.shared.rawPreference)
            progress(0.3)
            let (result, bytesPerPixel) = await Task.detached(priority: .userInitiated) {
                autoreleasepool { () -> (MagicWandResult, Double?) in
                    let result = Analyzer().analyze(photo.image)
                    // Оценка размера для S13: JPEG 0.9 пробной копии (2048 px) с результатом этого файла.
                    let sample = PhotoExporter.estimateSample(photo, params: result.params, analysis: result.analysis, watermark: nil)
                    let bytes = sample.flatMap {
                        PhotoExporter.estimatedBytes(sample: $0, fullSize: photo.pixelSize, settings: PhotoExportSettings())
                    }
                    let pixels = photo.pixelSize.width * photo.pixelSize.height
                    return (result, bytes.map { Double($0) / pixels })
                }
            }.value
            item.pixels = photo.pixelSize.width * photo.pixelSize.height
            item.bytesPerPixel = bytesPerPixel
            edit = EditState(magicWand: result)
        }
        let existing = sessions.session(for: item.assetID)?.state
        let resolved = Self.resolveEdit(analyzed: edit, choice: choice, existing: existing)
        item.edit = resolved.edit
        // Сессия файла: при открытии в редакторе — Continue editing с этими правками.
        if resolved.saveSession {
            sessions.save(EditSession(assetID: item.assetID, state: resolved.edit, updatedAt: Date()))
        }
        progress(1)
        return item
    }

    /// Правки файла в пачке (решение владельца 2026-12-10):
    /// - «Auto for each» и у файла уже есть сохранённые правки — берутся они, сессия не перезаписывается;
    /// - «Auto for each» без сессии — Magic Wand этого файла;
    /// - пресет — поверх анализа файла (D16), даже если правки были: пользователь выбрал пресет явно.
    static func resolveEdit(analyzed: EditState, choice: BatchJob.Choice, existing: EditState?) -> (edit: EditState, saveSession: Bool) {
        switch choice {
        case .preset(let id, let name, let params):
            var edit = analyzed
            edit.apply(preset: Preset(id: id, name: name, params: params, isBuiltIn: false, createdAt: Date(), order: 0))
            return (edit, true)
        default:
            if let existing { return (existing, false) }
            return (analyzed, true)
        }
    }

    func export(_ item: BatchJob.Item, job: BatchJob, folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let edit = item.edit else { throw ExportFailure.unsupported }
        let info = MediaSaver.sourceInfo(assetID: item.assetID)
        let watermark = pro.watermark
        let url: URL
        if item.isVideo {
            let loaded = try await VideoAssetLoader.load(assetID: item.assetID, progress: Self.scaled(progress, 0, 0))
            let key = TimelineCache.Key(assetID: item.assetID, modified: loaded.modified)
            var timeline = cache.timeline(for: key)
            if timeline == nil {
                timeline = try await VideoAnalyzer().analyze(asset: loaded.asset, progress: Self.scaled(progress, 0, 0))
            }
            let facts: VideoFacts
            if let known = item.video { facts = known } else { facts = try await VideoFacts.load(loaded.asset) }
            if let free = ExportFiles.availableCapacity(), free < facts.estimatedBytes(job.resolution, factor: job.videoBitrateFactor) * 12 / 10 {
                throw ExportFailure.noSpace
            }
            let state = VideoRenderState()
            state.params = edit.params
            state.timeline = timeline ?? .identity
            state.watermark = watermark
            let name = ExportFiles.outputName(source: info.filename, fallback: "Video", fileExtension: MediaExport.videoExtension(for: loaded.asset))
            url = ExportFiles.unique(name, in: folder)
            try await MediaExport.writeVideo(asset: loaded.asset, state: state, resolution: job.resolution,
                                             bitrateFactor: job.videoBitrateFactor, facts: facts, to: url,
                                             progress: Self.scaled(progress, 0, 0.95))
        } else {
            let photo = try await PhotoLoader.load(assetID: item.assetID, preference: AppSettings.shared.rawPreference)
            let name = ExportFiles.outputName(source: info.filename, fallback: "Photo", fileExtension: job.photoSettings.format.fileExtension)
            url = ExportFiles.unique(name, in: folder)
            progress(0.2)
            try await MediaExport.writePhoto(photo, params: edit.params, analysis: edit.analysis, watermark: watermark,
                                             settings: job.photoSettings, to: url)
        }
        try Task.checkCancellation()
        try await MediaSaver.save(file: url, isVideo: item.isVideo, source: info)
        progress(1)
        return url.lastPathComponent
    }

    /// Доля прогресса файла: колбэки приходят с очередей AVFoundation/PhotoKit — замыкание создаётся вне `@MainActor`.
    nonisolated static func scaled(
        _ progress: @escaping @Sendable (Double) -> Void, _ offset: Double, _ scale: Double
    ) -> @Sendable (Double) -> Void {
        { value in progress(offset + value * scale) }
    }
}
