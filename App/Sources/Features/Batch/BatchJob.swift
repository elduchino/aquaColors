import AquaEngine
import Foundation
import SwiftData

/// Пачка S12 (D14): постоянная очередь в SwiftData. Фаза 1 — анализ каждого файла (сессия, без рендера),
/// фаза 2 — рендер и сохранение с параметрами S13. Чистая логика: тестируется без PhotoKit.
struct BatchJob: Codable, Equatable, Identifiable, Sendable {
    /// Что применить к файлам.
    enum Choice: Codable, Equatable, Sendable {
        /// Magic Wand на каждом файле (по умолчанию).
        case auto
        /// Пресет поверх анализа каждого файла (D16).
        case preset(id: String, name: String, params: Params)
    }

    enum Phase: String, Codable, Sendable {
        /// Фаза 1: очередь S12.
        case analyzing
        /// Анализ закончен, ждём параметров S13.
        case awaitingExport
        /// Фаза 2: рендер и сохранение.
        case exporting
        /// Готово (S14 со сводкой).
        case finished
        /// Отменено до экспорта: ничего не сохранено.
        case cancelled
    }

    enum Status: Codable, Equatable, Sendable {
        case waiting
        case processing
        case done
        /// Пропущен с причиной (битый, нет доступа, нет места…).
        case failed(ExportFailureCode)
        /// Cancel до начала обработки.
        case cancelled
        /// Приложение было закрыто посреди работы (восстановление).
        case notProcessed
    }

    struct Item: Codable, Equatable, Identifiable, Sendable {
        var assetID: String
        var isVideo: Bool
        var status: Status = .waiting
        /// Правки после фазы 1 (они же — сессия файла).
        var edit: EditState?
        /// Видео: сведения для оценки размера.
        var video: VideoFacts?
        /// Фото: размер в пикселях и оценка байт на пиксель при JPEG 0.9 (для суммарной оценки S13).
        var pixels: Double?
        var bytesPerPixel: Double?
        /// Имя результата во временной папке (Share для всех сохранённых).
        var outputName: String?

        var id: String { assetID }

        init(assetID: String, isVideo: Bool) {
            self.assetID = assetID
            self.isVideo = isVideo
        }
    }

    var id: UUID
    var createdAt: Date
    var choice: Choice
    var phase: Phase = .analyzing
    var items: [Item]
    var photoSettings = PhotoExportSettings()
    var resolution: VideoResolution = .original
    /// Качество видео (S13 / S16); `nil` — High (пачки, созданные до этапа 6).
    var videoQuality: VideoQuality?

    var videoBitrateFactor: Double { (videoQuality ?? .high).bitrateFactor }
    /// Папка результатов во `tmp/Export` (имя подпапки).
    var folderName: String

    init(id: UUID = UUID(), createdAt: Date = Date(), choice: Choice, items: [Item]) {
        self.id = id
        self.createdAt = createdAt
        self.choice = choice
        self.items = items
        folderName = id.uuidString
    }

    // MARK: Очередь

    var hasPhotos: Bool { items.contains { !$0.isVideo } }
    var hasVideos: Bool { items.contains(where: \.isVideo) }

    /// Следующий файл текущей фазы.
    var nextIndex: Int? {
        guard phase == .analyzing || phase == .exporting else { return nil }
        return items.firstIndex { $0.status == .waiting }
    }

    /// Обработанные в этой фазе (готовые, пропущенные, отменённые) — для «4 of 12».
    var finishedCount: Int { items.filter { $0.status != .waiting && $0.status != .processing }.count }

    /// Номер текущего файла «N of M».
    var currentNumber: Int { min(finishedCount + 1, items.count) }

    /// Общий прогресс фазы с долей текущего файла.
    func progress(current fraction: Double = 0) -> Double {
        guard !items.isEmpty else { return 1 }
        let processing = items.contains { $0.status == .processing } ? min(max(fraction, 0), 1) : 0
        return min(1, (Double(finishedCount) + processing) / Double(items.count))
    }

    mutating func start(_ index: Int) {
        items[index].status = .processing
    }

    mutating func finish(_ index: Int) {
        items[index].status = .done
        advanceIfPhaseComplete()
    }

    mutating func fail(_ index: Int, _ reason: ExportFailureCode) {
        items[index].status = .failed(reason)
        advanceIfPhaseComplete()
    }

    /// Текущий файл прерван (уход в фон, отмена задачи системой) — вернуть в очередь.
    mutating func requeue(_ index: Int) {
        if items[index].status == .processing { items[index].status = .waiting }
    }

    /// Cancel: не начатые файлы отменяются, готовые остаются. В фазе 1 сохранять нечего — пачка отменена;
    /// в фазе 2 — итоговая сводка (сохранённые не теряются).
    mutating func cancel() {
        for index in items.indices where [.waiting, .processing, .notProcessed].contains(items[index].status) {
            items[index].status = .cancelled
        }
        switch phase {
        case .analyzing, .awaitingExport: phase = .cancelled
        case .exporting: phase = .finished
        case .finished, .cancelled: break
        }
    }

    /// Фаза закончилась: после анализа — ждём S13 (если есть что сохранять), после экспорта — сводка.
    private mutating func advanceIfPhaseComplete() {
        guard !items.contains(where: { $0.status == .waiting || $0.status == .processing }) else { return }
        switch phase {
        case .analyzing:
            phase = items.contains { $0.status == .done } ? .awaitingExport : .finished
        case .exporting:
            phase = .finished
        default:
            break
        }
    }

    /// S13 → Save: проанализированные файлы встают в очередь экспорта, пропущенные остаются пропущенными.
    mutating func beginExport(settings: PhotoExportSettings, resolution: VideoResolution, videoQuality: VideoQuality = .high) {
        self.videoQuality = videoQuality
        guard phase == .awaitingExport else { return }
        photoSettings = settings
        self.resolution = resolution
        phase = .exporting
        for index in items.indices where items[index].status == .done {
            items[index].status = .waiting
        }
    }

    // MARK: Восстановление

    /// При запуске после принудительного закрытия: начатые и не начатые файлы — «not processed».
    /// Готовые не теряются. Возвращает `true`, если есть что продолжить.
    @discardableResult
    mutating func markInterrupted() -> Bool {
        guard phase == .analyzing || phase == .exporting else { return false }
        var changed = false
        for index in items.indices where items[index].status == .processing || items[index].status == .waiting {
            items[index].status = .notProcessed
            changed = true
        }
        return changed || items.contains { $0.status == .notProcessed }
    }

    /// Resume: «not processed» → снова в очередь той же фазы.
    mutating func resume() {
        for index in items.indices where items[index].status == .notProcessed {
            items[index].status = .waiting
        }
        advanceIfPhaseComplete()
    }

    var isUnfinished: Bool { phase == .analyzing || phase == .exporting || phase == .awaitingExport }

    // MARK: Сводка и оценка

    var savedCount: Int { phase == .finished ? items.filter { $0.status == .done }.count : 0 }

    var skipped: [(assetID: String, reason: ExportFailureCode)] {
        items.compactMap { item in
            if case .failed(let reason) = item.status { return (item.assetID, reason) }
            return nil
        }
    }

    var cancelledCount: Int { items.filter { $0.status == .cancelled || $0.status == .notProcessed }.count }

    /// Суммарная оценка размера для S13 (только проанализированные файлы).
    func estimatedBytes(settings: PhotoExportSettings, resolution: VideoResolution, videoQuality: VideoQuality = .high) -> Int64 {
        items.filter { $0.status == .done || $0.status == .waiting }.reduce(Int64(0)) { total, item in
            if item.isVideo {
                return total + (item.video?.estimatedBytes(resolution, factor: videoQuality.bitrateFactor) ?? 0)
            }
            guard let pixels = item.pixels, let bpp = item.bytesPerPixel else { return total }
            return total + Int64(pixels * bpp * BatchJob.formatFactor(settings))
        }
    }

    /// Пересчёт оценки JPEG 0.9 на другие формат и качество (по кадрам владельца, см. `PhotoExporter`).
    static func formatFactor(_ settings: PhotoExportSettings) -> Double {
        switch settings.format {
        case .jpeg: 1
        case .heif: 0.75
        case .png: 5
        }
    }
}

/// Причина пропуска, которую можно сохранить (ошибка системы — только текстом в логе).
enum ExportFailureCode: String, Codable, Sendable {
    case noSpace
    case noAccess
    case sourceUnavailable
    case unsupported
    case videoLimit
    case other

    init(_ failure: ExportFailure) {
        switch failure {
        case .noSpace: self = .noSpace
        case .noAccess: self = .noAccess
        case .sourceUnavailable: self = .sourceUnavailable
        case .unsupported: self = .unsupported
        case .videoLimit: self = .videoLimit
        case .other: self = .other
        }
    }

    var failure: ExportFailure {
        switch self {
        case .noSpace: .noSpace
        case .noAccess: .noAccess
        case .sourceUnavailable: .sourceUnavailable
        case .unsupported: .unsupported
        case .videoLimit: .videoLimit
        case .other: .other("")
        }
    }
}

// MARK: Хранение

@MainActor
protocol BatchJobStore: AnyObject {
    func jobs() -> [BatchJob]
    func save(_ job: BatchJob)
    func delete(id: UUID)
}

/// Пачка в SwiftData: JSON `BatchJob` (статусы, фаза, параметры, правки файлов).
@Model
final class BatchJobRecord {
    @Attribute(.unique) var jobID: UUID
    var createdAt: Date
    var payload: Data

    init(jobID: UUID, createdAt: Date, payload: Data) {
        self.jobID = jobID
        self.createdAt = createdAt
        self.payload = payload
    }
}

@MainActor
final class SwiftDataBatchStore: BatchJobStore {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func jobs() -> [BatchJob] {
        let records = (try? context.fetch(FetchDescriptor<BatchJobRecord>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return records.compactMap { try? JSONDecoder().decode(BatchJob.self, from: $0.payload) }
    }

    func save(_ job: BatchJob) {
        guard let data = try? JSONEncoder().encode(job) else { return }
        let id = job.id
        if let record = try? context.fetch(FetchDescriptor<BatchJobRecord>(predicate: #Predicate { $0.jobID == id })).first {
            record.payload = data
        } else {
            context.insert(BatchJobRecord(jobID: job.id, createdAt: job.createdAt, payload: data))
        }
        // Сразу на диск: принудительное закрытие не должно терять статусы.
        try? context.save()
    }

    func delete(id: UUID) {
        try? context.delete(model: BatchJobRecord.self, where: #Predicate { $0.jobID == id })
        try? context.save()
    }
}

@MainActor
final class InMemoryBatchStore: BatchJobStore {
    private(set) var saved: [UUID: BatchJob] = [:]

    init(_ jobs: [BatchJob] = []) {
        for job in jobs { saved[job.id] = job }
    }

    func jobs() -> [BatchJob] { saved.values.sorted { $0.createdAt < $1.createdAt } }
    func save(_ job: BatchJob) { saved[job.id] = job }
    func delete(id: UUID) { saved[id] = nil }
}
