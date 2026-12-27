@preconcurrency import AVFoundation
import CoreLocation
import Foundation
import os
import Photos
import SwiftUI
import AquaEngine

/// Почему экспорт не удался — человеческим языком (S13, ошибка сохранения). Правки при этом не теряются.
enum ExportFailure: Error, Equatable, Sendable {
    /// Нет места на устройстве.
    case noSpace
    /// Нет права добавлять в «Фото» (отказ, ограничение).
    case noAccess
    /// Исходный файл недоступен (удалён, не скачан из iCloud).
    case sourceUnavailable
    /// Файл повреждён или формат не поддерживается.
    case unsupported
    /// Видео длиннее 10 минут или больше 4K (лимит MVP).
    case videoLimit
    case other(String)

    var title: LocalizedStringKey {
        switch self {
        case .noSpace: "export.failure.noSpace.title"
        case .noAccess: "export.failure.noAccess.title"
        case .sourceUnavailable: "export.failure.source.title"
        case .unsupported: "export.failure.unsupported.title"
        case .videoLimit: "export.failure.videoLimit.title"
        case .other: "export.failure.other.title"
        }
    }

    /// Текст причины (для экрана ошибки и сводки пачки).
    var message: String {
        switch self {
        case .noSpace: String(localized: "export.failure.noSpace.message")
        case .noAccess: String(localized: "export.failure.noAccess.message")
        case .sourceUnavailable: String(localized: "export.failure.source.message")
        case .unsupported: String(localized: "export.failure.unsupported.message")
        case .videoLimit: String(localized: "export.failure.videoLimit.message")
        case .other(let detail): String(localized: "export.failure.other.message \(detail)")
        }
    }

    /// Короткая причина пропуска файла в пачке.
    var shortReason: String {
        switch self {
        case .noSpace: String(localized: "batch.reason.noSpace")
        case .noAccess: String(localized: "batch.reason.noAccess")
        case .sourceUnavailable: String(localized: "batch.reason.source")
        case .unsupported: String(localized: "batch.reason.unsupported")
        case .videoLimit: String(localized: "batch.reason.videoLimit")
        case .other: String(localized: "batch.reason.other")
        }
    }

    /// Кнопка Open Settings имеет смысл (доступ, место).
    var offersSettings: Bool { self == .noAccess || self == .noSpace }

    static let photosErrorDomain = "PHPhotosErrorDomain"

    /// Ошибка системы → причина. Смотрит и вложенные ошибки (`NSUnderlyingErrorKey`).
    static func from(_ error: Error) -> ExportFailure {
        if let failure = error as? ExportFailure { return failure }
        if error is VideoLimitError { return .videoLimit }
        var current: NSError? = error as NSError
        while let ns = current {
            switch (ns.domain, ns.code) {
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
                 (photosErrorDomain, 3305), (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue):
                return .noSpace
            case (photosErrorDomain, 3310), (photosErrorDomain, 3311):
                return .noAccess
            case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError):
                return .sourceUnavailable
            default:
                current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        if error is PhotoLoadError || error is VideoLoadError { return .sourceUnavailable }
        return .other(error.localizedDescription)
    }
}

/// Сохранение в «Фото»: только новая копия (Save New, D15), дата создания и геометка — из исходника.
/// Альбомы не создаются. Блок изменений PhotoKit выполняется на его очереди — создаётся вне `@MainActor`.
enum MediaSaver {
    static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "export")

    /// Есть ли право добавить файл: у Limited и Full добавление разрешено; при отказе — ошибка до рендера.
    static func accessFailure() -> ExportFailure? {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .denied, .restricted: .noAccess
        default: nil
        }
    }

    /// Дата съёмки и геометка исходного ассета.
    struct SourceInfo: @unchecked Sendable {
        var creationDate: Date?
        var location: CLLocation?
        var filename: String?
    }

    @MainActor
    static func sourceInfo(assetID: String) -> SourceInfo {
        if let example = ExampleMedia(assetID: assetID) { return SourceInfo(filename: example.filename) }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            return SourceInfo()
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto } ?? resources.first
        return SourceInfo(creationDate: asset.creationDate, location: asset.location, filename: primary?.originalFilename)
    }

    /// Добавить файл новой копией. Возвращает `localIdentifier` нового ассета.
    @discardableResult
    static func save(file: URL, isVideo: Bool, source: SourceInfo) async throws -> String? {
        if let failure = accessFailure() { throw failure }
        let created = CreatedID()
        do {
            try await PHPhotoLibrary.shared().performChanges(changes(file: file, isVideo: isVideo, source: source, created: created))
        } catch {
            log.error("save to Photos failed: \(error.localizedDescription, privacy: .public)")
            throw ExportFailure.from(error)
        }
        return created.value
    }

    /// Блок изменений вызывается на очереди PhotoKit: замыкание не должно наследовать `@MainActor`.
    private nonisolated static func changes(file: URL, isVideo: Bool, source: SourceInfo, created: CreatedID) -> @Sendable () -> Void {
        {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = file.lastPathComponent
            request.addResource(with: isVideo ? .video : .photo, fileURL: file, options: options)
            request.creationDate = source.creationDate
            request.location = source.location
            created.value = request.placeholderForCreatedAsset?.localIdentifier
        }
    }

    // MARK: Edit Existing (D19)

    /// Правка оригинала фото: `PHContentEditingInput` → `PHContentEditingOutput` с `PHAdjustmentData`
    /// (`EditAdjustment`: формат приложения, версия, `Params` в JSON) и отрендеренным JPEG. Правка обратима
    /// в «Фото» (Revert). База рендера — текущая версия (её и показывал редактор), поэтому
    /// `canHandleAdjustmentData` всегда `false`.
    static func replaceOriginal(assetID: String, renderedJPEG: URL, params: Params) async throws {
        if let failure = accessFailure() { throw failure }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                || PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited else { throw ExportFailure.noAccess }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw ExportFailure.sourceUnavailable
        }
        let input = try await contentEditingInput(for: asset)
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = try EditAdjustment.make(params: params)
        do {
            try? FileManager.default.removeItem(at: output.renderedContentURL)
            try FileManager.default.copyItem(at: renderedJPEG, to: output.renderedContentURL)
        } catch {
            throw ExportFailure.from(error)
        }
        do {
            try await PHPhotoLibrary.shared().performChanges(editChanges(asset: asset, output: output))
        } catch {
            log.error("edit existing failed: \(error.localizedDescription, privacy: .public)")
            throw ExportFailure.from(error)
        }
    }

    private struct EditingInput: @unchecked Sendable {
        let input: PHContentEditingInput?
        let error: Error?
    }

    private static func contentEditingInput(for asset: PHAsset) async throws -> PHContentEditingInput {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = EditAdjustment.canHandle
        let result: EditingInput = await withCheckedContinuation { continuation in
            asset.requestContentEditingInput(with: options, completionHandler: inputHandler(continuation))
        }
        if let error = result.error { throw ExportFailure.from(error) }
        guard let input = result.input else { throw ExportFailure.sourceUnavailable }
        return input
    }

    /// Обработчик PhotoKit — вне `@MainActor`.
    private nonisolated static func inputHandler(
        _ continuation: CheckedContinuation<EditingInput, Never>
    ) -> @Sendable (PHContentEditingInput?, [AnyHashable: Any]) -> Void {
        { input, info in
            continuation.resume(returning: EditingInput(input: input, error: info[PHContentEditingInputErrorKey] as? Error))
        }
    }

    private nonisolated static func editChanges(asset: PHAsset, output: PHContentEditingOutput) -> @Sendable () -> Void {
        nonisolated(unsafe) let output = output
        return {
            let request = PHAssetChangeRequest(for: asset)
            request.contentEditingOutput = output
        }
    }

    private final class CreatedID: @unchecked Sendable {
        private let lock = NSLock()
        private var id: String?
        var value: String? {
            get { lock.withLock { id } }
            set { lock.withLock { id = newValue } }
        }
    }
}

/// Временные файлы экспорта: `tmp/Export/`. Файлы Share и S14 удаляются после закрытия листа,
/// всё остальное — при следующем запуске.
enum ExportFiles {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
    }

    /// Новая папка для одного экспорта (одного файла или пачки).
    static func makeFolder() throws -> URL {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Имя результата: «<имя исходника>-corrected.<расширение>».
    static func outputName(source: String?, fallback: String, fileExtension: String) -> String {
        let stem = source.map { ($0 as NSString).deletingPathExtension } ?? fallback
        let safe = stem.isEmpty ? fallback : stem
        return "\(safe)-corrected.\(fileExtension)"
    }

    /// Адрес в папке без перезаписи: «name.jpg», затем «name-2.jpg»… (одинаковые имена исходников в пачке).
    static func unique(_ name: String, in folder: URL) -> URL {
        var url = folder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem)-\(index).\(ext)")
            index += 1
        }
        return url
    }

    static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    /// При запуске: остатки прошлых экспортов (Share, прерванные пачки).
    static func purge(directory: URL = ExportFiles.directory) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Свободное место для записи, байт (`nil` — неизвестно).
    static func availableCapacity() -> Int64? {
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
