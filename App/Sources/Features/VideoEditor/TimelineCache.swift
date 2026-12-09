import AquaVideo
import CryptoKit
import Foundation

/// Кэш анализа видео: `VideoTimeline` файлом в `Application Support/Timelines/` (повторно открытый ролик
/// не анализируется заново). Один файл на ассет (имя — SHA-256 от `localIdentifier`); внутри — дата изменения
/// ассета: другая дата (ролик изменён в «Фото») — промах, файл удаляется. Предел — последние `maxCount`
/// роликов и `maxBytes` всего, старые (по времени последнего использования) удаляются.
/// Discard сессии кэш не трогает; Start over перезаписывает.
final class TimelineCache: Sendable {
    /// Ключ: ассет и дата его изменения.
    struct Key: Hashable, Sendable {
        var assetID: String
        var modified: Date?

        /// Ссылка, которая хранится в сессии (`EditState.timelineKey`).
        var id: String {
            "\(TimelineCache.fileStem(assetID))@\(modified.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "-")"
        }
    }

    private struct Entry: Codable {
        var version: Int
        var assetID: String
        var modified: Date?
        var timeline: VideoTimeline
    }

    /// Версия формата: при смене модели анализа старые файлы считаются промахом.
    static let formatVersion = 1

    let directory: URL
    let maxCount: Int
    let maxBytes: Int

    static let shared: TimelineCache = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return TimelineCache(directory: base.appendingPathComponent("Timelines", isDirectory: true))
    }()

    init(directory: URL, maxCount: Int = 50, maxBytes: Int = 200 * 1024 * 1024) {
        self.directory = directory
        self.maxCount = maxCount
        self.maxBytes = maxBytes
    }

    static func fileStem(_ assetID: String) -> String {
        SHA256.hash(data: Data(assetID.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    private func url(for assetID: String) -> URL {
        directory.appendingPathComponent(Self.fileStem(assetID)).appendingPathExtension("json")
    }

    /// Таймлайн ассета, если он есть и дата изменения совпадает. Использование отмечается (для вытеснения).
    func timeline(for key: Key) -> VideoTimeline? {
        let file = url(for: key.assetID)
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.version == Self.formatVersion,
              entry.assetID == key.assetID, Self.sameDate(entry.modified, key.modified) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return entry.timeline
    }

    func store(_ timeline: VideoTimeline, for key: Key) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            // Кэш пересчитывается — в резервную копию не нужен.
            var dir = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        let entry = Entry(version: Self.formatVersion, assetID: key.assetID, modified: key.modified, timeline: timeline)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url(for: key.assetID), options: .atomic)
        prune()
    }

    func remove(assetID: String) {
        try? FileManager.default.removeItem(at: url(for: assetID))
    }

    /// Файлы кэша: число и общий размер (для тестов и отчёта).
    var usage: (count: Int, bytes: Int) {
        let files = entries()
        return (files.count, files.reduce(0) { $0 + $1.bytes })
    }

    /// Оставить самые недавно использованные: не больше `maxCount` файлов и `maxBytes` всего.
    func prune() {
        var count = 0, bytes = 0
        for file in entries().sorted(by: { $0.used > $1.used }) {
            count += 1
            bytes += file.bytes
            if count > maxCount || bytes > maxBytes {
                try? FileManager.default.removeItem(at: file.url)
            }
        }
    }

    private func entries() -> [(url: URL, used: Date, bytes: Int)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.filter { $0.pathExtension == "json" }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }
    }

    private static func sameDate(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 0.001
        default: false
        }
    }
}
