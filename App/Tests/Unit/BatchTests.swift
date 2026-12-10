import AquaEngine
import Foundation
import Testing
@testable import DiveColorCorrector

/// Пачка S12 (D14): очередь, статусы, Cancel, пропуск битых, фон, восстановление после закрытия.
/// PhotoKit не нужен: `BatchCenter` работает с подделкой `BatchWorker` и хранилищем в памяти.
@MainActor
struct BatchTests {
    /// Подделка исполнителя: «битые» файлы падают, экспорт пишет пустой файл, задержка — для Cancel и фона.
    final class FakeWorker: BatchWorker {
        var brokenOnAnalyze: Set<String> = []
        var brokenOnExport: Set<String> = []
        var delay: Duration = .zero
        private(set) var analyzed: [String] = []
        private(set) var exported: [String] = []

        func analyze(_ item: BatchJob.Item, choice: BatchJob.Choice,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> BatchJob.Item {
            if delay > .zero { try await Task.sleep(for: delay) }
            progress(0.5)
            if brokenOnAnalyze.contains(item.assetID) { throw CocoaError(.fileReadNoSuchFile) }
            analyzed.append(item.assetID)
            var result = item
            result.pixels = 1_000_000
            result.bytesPerPixel = 0.5
            return result
        }

        func export(_ item: BatchJob.Item, job: BatchJob, folder: URL,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> String {
            if delay > .zero { try await Task.sleep(for: delay) }
            if brokenOnExport.contains(item.assetID) { throw CocoaError(.fileWriteOutOfSpace) }
            let name = "\(item.assetID)-corrected.jpg"
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent(name))
            exported.append(item.assetID)
            return name
        }
    }

    static func items(_ ids: [String]) -> [BatchJob.Item] {
        ids.map { BatchJob.Item(assetID: $0, isVideo: false) }
    }

    static func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BatchTests-\(UUID().uuidString)", isDirectory: true)
    }

    /// Ждёт, пока очередь остановится (или условие выполнится).
    static func waitUntil(_ timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Модель

    @Test func progressAndCounter() {
        var job = BatchJob(choice: .auto, items: Self.items(["a", "b", "c", "d"]))
        #expect(job.nextIndex == 0)
        #expect(job.currentNumber == 1)
        job.start(0)
        #expect(job.progress(current: 0.5) == 0.125)
        job.finish(0)
        job.start(1)
        job.fail(1, .sourceUnavailable)
        #expect(job.currentNumber == 3)
        #expect(job.progress() == 0.5)
        #expect(job.nextIndex == 2)
        job.finish(2)
        job.finish(3)
        #expect(job.phase == .awaitingExport)
        #expect(job.nextIndex == nil)
    }

    @Test func allBrokenFinishesWithoutExport() {
        var job = BatchJob(choice: .auto, items: Self.items(["a"]))
        job.start(0)
        job.fail(0, .unsupported)
        #expect(job.phase == .finished)
        #expect(job.savedCount == 0)
        #expect(job.skipped.count == 1)
    }

    @Test func jobRoundTripsThroughJSON() throws {
        var params = Params()
        params[.saturation] = 1.2
        var job = BatchJob(choice: .preset(id: "x", name: "Red Sea", params: params), items: Self.items(["a", "b"]))
        job.start(0)
        job.fail(0, .noSpace)
        let decoded = try JSONDecoder().decode(BatchJob.self, from: JSONEncoder().encode(job))
        #expect(decoded == job)
    }

    @Test func estimateUsesFormatFactor() {
        var job = BatchJob(choice: .auto, items: Self.items(["a", "b"]))
        for index in job.items.indices {
            job.items[index].pixels = 1_000_000
            job.items[index].bytesPerPixel = 0.5
            job.start(index)
            job.finish(index)
        }
        let jpeg = job.estimatedBytes(settings: PhotoExportSettings(format: .jpeg), resolution: .original)
        let heif = job.estimatedBytes(settings: PhotoExportSettings(format: .heif), resolution: .original)
        #expect(jpeg == 1_000_000)
        #expect(heif < jpeg)
    }

    // MARK: Очередь

    @Test func fullFlowSkipsBrokenFileAndSummarizes() async throws {
        let store = InMemoryBatchStore()
        let worker = FakeWorker()
        worker.brokenOnAnalyze = ["broken"]
        worker.brokenOnExport = ["full"]
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BatchCenter(store: store, worker: worker, folderRoot: root)

        center.start(items: Self.items(["a", "broken", "b", "full"]), choice: .auto)
        await Self.waitUntil { center.job?.phase == .awaitingExport && !center.isRunning }
        let analyzed = try #require(center.job)
        #expect(analyzed.items.map(\.status) == [.done, .failed(.sourceUnavailable), .done, .done])
        #expect(analyzed.estimatedBytes(settings: PhotoExportSettings(), resolution: .original) == 1_500_000)
        #expect(store.jobs().first?.phase == .awaitingExport)

        center.beginExport(settings: PhotoExportSettings(), resolution: .original)
        await Self.waitUntil { center.job?.phase == .finished && !center.isRunning }
        let finished = try #require(center.job)
        #expect(finished.savedCount == 2)
        #expect(finished.skipped.map(\.reason) == [.sourceUnavailable, .noSpace])
        #expect(worker.exported == ["a", "b"])
        #expect(center.savedFiles.map(\.lastPathComponent) == ["a-corrected.jpg", "b-corrected.jpg"])

        // Done: запись и временная папка удаляются.
        let folder = try #require(center.folder)
        center.close()
        #expect(center.job == nil)
        #expect(store.jobs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func cancelDuringAnalysisSavesNothing() async throws {
        let worker = FakeWorker()
        worker.delay = .milliseconds(100)
        let center = BatchCenter(store: InMemoryBatchStore(), worker: worker, folderRoot: Self.tempRoot())
        center.start(items: Self.items(["a", "b", "c"]), choice: .auto)
        await Self.waitUntil { center.job?.items.first?.status == .done }
        center.cancel()
        let job = try #require(center.job)
        #expect(job.phase == .cancelled)
        #expect(job.items.map(\.status) == [.done, .cancelled, .cancelled])
        #expect(!center.isRunning)
        try await Task.sleep(for: .milliseconds(200))
        #expect(worker.analyzed == ["a"])
    }

    @Test func cancelDuringExportKeepsSavedFiles() async throws {
        let worker = FakeWorker()
        let root = Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BatchCenter(store: InMemoryBatchStore(), worker: worker, folderRoot: root)
        center.start(items: Self.items(["a", "b", "c"]), choice: .auto)
        await Self.waitUntil { center.job?.phase == .awaitingExport && !center.isRunning }
        worker.delay = .milliseconds(100)
        center.beginExport(settings: PhotoExportSettings(), resolution: .original)
        await Self.waitUntil { center.job?.items.first?.outputName != nil }
        center.cancel()
        let job = try #require(center.job)
        #expect(job.phase == .finished)
        #expect(job.savedCount == 1)
        #expect(job.cancelledCount == 2)
    }

    @Test func backgroundRequeuesCurrentItemAndResumes() async throws {
        let worker = FakeWorker()
        worker.delay = .milliseconds(150)
        let center = BatchCenter(store: InMemoryBatchStore(), worker: worker, folderRoot: Self.tempRoot())
        center.start(items: Self.items(["a", "b"]), choice: .auto)
        await Self.waitUntil { center.job?.items.first?.status == .processing }
        center.scenePhaseChanged(isBackground: true)
        #expect(center.job?.items.first?.status == .waiting)
        await Self.waitUntil { !center.isRunning }
        #expect(worker.analyzed.isEmpty)

        center.scenePhaseChanged(isBackground: false)
        await Self.waitUntil { center.job?.phase == .awaitingExport && !center.isRunning }
        #expect(center.job?.items.map(\.status) == [.done, .done])
        #expect(worker.analyzed == ["a", "b"])
    }

    // MARK: Восстановление

    @Test func relaunchMarksUnfinishedAndResumes() async throws {
        var job = BatchJob(choice: .auto, items: Self.items(["a", "b", "c"]))
        job.start(0)
        job.finish(0)
        job.start(1)
        var old = BatchJob(createdAt: .distantPast, choice: .auto, items: Self.items(["z"]))
        old.start(0)
        old.finish(0)
        old.beginExport(settings: PhotoExportSettings(), resolution: .original)
        old.start(0)
        old.finish(0)
        let store = InMemoryBatchStore([old, job])
        let worker = FakeWorker()
        let center = BatchCenter(store: store, worker: worker, folderRoot: Self.tempRoot())

        center.recoverAtLaunch()
        let interrupted = try #require(center.interrupted)
        #expect(interrupted.id == job.id)
        #expect(interrupted.items.map(\.status) == [.done, .notProcessed, .notProcessed])
        #expect(store.jobs().map(\.id) == [job.id])  // завершённая пачка удалена

        _ = center.resumeInterrupted()
        await Self.waitUntil { center.job?.phase == .awaitingExport && !center.isRunning }
        #expect(center.job?.items.map(\.status) == [.done, .done, .done])
        #expect(worker.analyzed == ["b", "c"])
    }

    @Test func relaunchKeepsAwaitingExportAndDiscardRemovesIt() throws {
        var job = BatchJob(choice: .auto, items: Self.items(["a"]))
        job.start(0)
        job.finish(0)
        let store = InMemoryBatchStore([job])
        let center = BatchCenter(store: store, worker: FakeWorker(), folderRoot: Self.tempRoot())
        center.recoverAtLaunch()
        #expect(center.interrupted?.phase == .awaitingExport)
        center.discardInterrupted()
        #expect(center.interrupted == nil)
        #expect(store.jobs().isEmpty)
    }

    /// «Auto for each» не перезаписывает сохранённые правки файла; пресет применяется явно (решение 2026-12-10).
    @Test func autoKeepsSavedEditsPresetOverrides() {
        let analyzed = EditState(analysis: .identity, autoParams: Params())
        var saved = analyzed
        saved.params[.saturation] = 1.3
        let keep = PhotoKitBatchWorker.resolveEdit(analyzed: analyzed, choice: .auto, existing: saved)
        #expect(keep.edit == saved)
        #expect(keep.saveSession == false)
        let fresh = PhotoKitBatchWorker.resolveEdit(analyzed: analyzed, choice: .auto, existing: nil)
        #expect(fresh.edit == analyzed)
        #expect(fresh.saveSession)
        var presetParams = Params()
        presetParams[.contrast] = 1.2
        let preset = PhotoKitBatchWorker.resolveEdit(analyzed: analyzed, choice: .preset(id: "p", name: "P", params: presetParams), existing: saved)
        #expect(preset.edit.presetID == "p")
        #expect(preset.edit.params[.contrast] == 1.2)
        #expect(preset.saveSession)
    }
}
