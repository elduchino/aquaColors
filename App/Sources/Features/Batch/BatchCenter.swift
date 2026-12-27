import Foundation
import Observation
import os
import UIKit

/// Исполнитель пачки S12 (D14): одна очередь на приложение, состояние после каждого шага — в SwiftData.
///
/// Фон: Core Image рендерит на GPU, а GPU в фоне без `BGContinuedProcessingTask` с ресурсом `.gpu` (нужен отдельный
/// entitlement) недоступен. Поэтому при уходе в фон текущий файл прерывается и возвращается в очередь
/// (`beginBackgroundTask` — чтобы успеть сохранить статусы), при возвращении очередь продолжается сама.
/// Принудительное закрытие: при запуске незавершённые файлы — «not processed», вопрос Resume / Discard.
@MainActor
@Observable
final class BatchCenter {
    static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "batch")

    /// Текущая пачка (экран очереди и потоки S13 / S14 смотрят на неё).
    private(set) var job: BatchJob?
    /// Доля текущего файла.
    private(set) var fileProgress = 0.0
    private(set) var isRunning = false
    /// Пачка, прерванная закрытием приложения: вопрос Resume / Discard в галерее.
    var interrupted: BatchJob?
    /// Миниатюра S14 (исходник первого сохранённого файла). Здесь, а не в `@State` экрана:
    /// лист S14 не видел обновление `@State`, выставленное из задачи.
    var summaryThumbnail: UIImage?

    @ObservationIgnored private let store: BatchJobStore
    @ObservationIgnored private let worker: BatchWorker
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let folderRoot: URL

    init(store: BatchJobStore, worker: BatchWorker, folderRoot: URL = ExportFiles.directory) {
        self.store = store
        self.worker = worker
        self.folderRoot = folderRoot
    }

    var folder: URL? { job.map { folderRoot.appendingPathComponent($0.folderName, isDirectory: true) } }

    /// Сохранённые файлы пачки во временной папке (Share для всех).
    var savedFiles: [URL] {
        guard let job, let folder else { return [] }
        return job.items.compactMap { item in
            guard item.status == .done, let name = item.outputName else { return nil }
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    // MARK: Запуск и восстановление

    /// При запуске: незавершённая пачка → «not processed» и вопрос; завершённые и отменённые записи удаляются.
    func recoverAtLaunch() {
        var latest: BatchJob?
        for var stored in store.jobs() {
            // Ждала S13 — продолжить можно и без «not processed»; в работе — незавершённые файлы помечаются.
            let resumable = stored.phase == .awaitingExport || (stored.isUnfinished && stored.markInterrupted())
            if resumable {
                if let previous = latest { store.delete(id: previous.id) }
                store.save(stored)
                latest = stored
            } else {
                store.delete(id: stored.id)
            }
        }
        if let latest {
            Self.log.info("interrupted batch \(latest.id, privacy: .public): \(latest.items.count) items, phase \(latest.phase.rawValue, privacy: .public)")
        }
        interrupted = latest
    }

    /// Новая пачка из галереи: фаза 1 стартует сразу.
    @discardableResult
    func start(items: [BatchJob.Item], choice: BatchJob.Choice) -> UUID {
        discardCurrent()
        let job = BatchJob(choice: choice, items: items)
        self.job = job
        summaryThumbnail = nil
        store.save(job)
        Self.log.info("batch \(job.id, privacy: .public): \(items.count) items")
        LaunchMetrics.logFootprint("batch start")
        run()
        return job.id
    }

    /// Resume после принудительного закрытия.
    func resumeInterrupted() -> UUID? {
        guard var stored = interrupted else { return nil }
        interrupted = nil
        stored.resume()
        job = stored
        store.save(stored)
        run()
        return stored.id
    }

    /// Discard: пачка забыта, временные файлы удалены. Сохранённое в «Фото» и сессии файлов остаются.
    func discardInterrupted() {
        guard let stored = interrupted else { return }
        interrupted = nil
        store.delete(id: stored.id)
        ExportFiles.remove([folderRoot.appendingPathComponent(stored.folderName)])
    }

    // MARK: Фазы

    /// S13 → Save: фаза 2 с выбранными параметрами.
    func beginExport(settings: PhotoExportSettings, resolution: VideoResolution, videoQuality: VideoQuality = .high) {
        guard var job, job.phase == .awaitingExport else { return }
        job.beginExport(settings: settings, resolution: resolution, videoQuality: videoQuality)
        self.job = job
        store.save(job)
        run()
    }

    /// Cancel: не начатые файлы отменяются, текущий прерывается, готовые сохраняются.
    func cancel() {
        guard var job else { return }
        task?.cancel()
        task = nil
        job.cancel()
        self.job = job
        store.save(job)
        isRunning = false
        endBackgroundTask()
    }

    /// Экран пачки закрыт (Done, назад после конца): запись и временные файлы удаляются.
    func close() {
        guard let job, !isRunning else { return }
        if job.phase == .awaitingExport {
            // S13 закрыт без Save: экспорт не нужен (правки уже в сессиях файлов).
            var cancelled = job
            cancelled.cancel()
            self.job = cancelled
        }
        discardCurrent()
    }

    private func discardCurrent() {
        guard let job, !isRunning else { return }
        store.delete(id: job.id)
        if let folder { ExportFiles.remove([folder]) }
        self.job = nil
        summaryThumbnail = nil
    }

    // MARK: Очередь

    private func run() {
        guard task == nil, !isInBackground, let job, job.nextIndex != nil else { return }
        isRunning = true
        task = Task { [weak self] in
            await self?.loop()
        }
    }

    private func loop() async {
        let token = task
        defer {
            if task == token {
                task = nil
                isRunning = false
                endBackgroundTask()
                // Вернулись из фона, пока прерванный файл ещё завершался, — продолжить.
                if !isInBackground { run() }
            }
        }
        while !Task.isCancelled, !isInBackground, var job, let index = job.nextIndex {
            job.start(index)
            self.job = job
            store.save(job)
            fileProgress = 0
            let item = job.items[index]
            let progress = Self.progressHandler(WeakRef(self))
            do {
                switch job.phase {
                case .analyzing:
                    let analyzed = try await worker.analyze(item, choice: job.choice, progress: progress)
                    try Task.checkCancellation()
                    guard var current = self.job, current.id == job.id else { return }
                    current.items[index] = analyzed
                    current.finish(index)
                    self.job = current
                case .exporting:
                    guard let folder else { return }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let name = try await worker.export(item, job: job, folder: folder, progress: progress)
                    try Task.checkCancellation()
                    guard var current = self.job, current.id == job.id else { return }
                    current.items[index].outputName = name
                    current.finish(index)
                    self.job = current
                default:
                    return
                }
            } catch {
                guard var current = self.job, current.id == job.id else { return }
                if error is CancellationError || Task.isCancelled || isInBackground {
                    // Cancel уже отметил файлы; уход в фон — файл вернётся в очередь.
                    if isInBackground { current.requeue(index) }
                } else {
                    let failure = ExportFailure.from(error)
                    Self.log.error("batch item failed: \(error.localizedDescription, privacy: .public)")
                    current.fail(index, ExportFailureCode(failure))
                }
                self.job = current
            }
            if let current = self.job { store.save(current) }
            LaunchMetrics.logFootprint("batch item \(index + 1)")
        }
    }

    private nonisolated static func progressHandler(_ ref: WeakRef<BatchCenter>) -> @Sendable (Double) -> Void {
        { value in Task { @MainActor in ref.value?.fileProgress = value } }
    }

    // MARK: Фон

    /// Уход в фон: текущий файл прерывается и возвращается в очередь (GPU в фоне недоступен);
    /// фоновое время — только на запись статусов. Возвращение — очередь продолжается.
    func scenePhaseChanged(isBackground: Bool) {
        guard isBackground != isInBackground else { return }
        isInBackground = isBackground
        if isBackground {
            guard task != nil else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "batch") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
            task?.cancel()
            if var job, let index = job.items.firstIndex(where: { $0.status == .processing }) {
                job.requeue(index)
                self.job = job
                store.save(job)
            }
            Self.log.info("batch paused in background")
        } else {
            run()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
