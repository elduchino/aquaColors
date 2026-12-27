import Foundation
import Observation
import SwiftUI

/// Тема (S16 → Appearance). Редактор всегда тёмный, тема меняет галерею, списки и настройки.
enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Куда сохранять фото (S16 → Photo Save Options; D15, D19).
enum PhotoSaveMode: String, CaseIterable, Identifiable, Sendable {
    /// Новая копия (по умолчанию, безопаснее).
    case saveNew
    /// Правка оригинала через `PHContentEditingOutput` (обратима в «Фото» → Revert). Только фото из медиатеки.
    case editExisting

    var id: String { rawValue }
}

/// Качество видео (S16 → Video Save Options): High — битрейт исходника, Medium — ×0.6.
enum VideoQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case high
    case medium

    var id: String { rawValue }

    /// Множитель битрейта к исходному (`VideoExporter.bitrateFactor`).
    var bitrateFactor: Double {
        switch self {
        case .high: 1.0
        case .medium: 0.6
        }
    }
}

/// Знак на экспорте у Pro (S16 → Watermark). Custom text — V1.1.
enum ProWatermarkMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case appName

    var id: String { rawValue }
}

/// Настройки S16 в `UserDefaults` (причина `CA92.1` в `PrivacyInfo`). Значения по умолчанию — из ТЗ и plan.md.
/// Наблюдаемый объект: экраны и `ProAccess` видят смену сразу.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Key {
        static let appearance = "settings.appearance"
        static let rawPreference = "settings.rawPreference"
        static let photoSaveMode = "settings.photoSaveMode"
        static let photoFormat = "settings.photoFormat"
        static let photoQuality = "settings.photoQuality"
        static let videoResolution = "settings.videoResolution"
        static let videoQuality = "settings.videoQuality"
        static let proWatermark = "settings.proWatermark"
    }

    @ObservationIgnored private let defaults: UserDefaults

    static let allKeys = [Key.appearance, Key.rawPreference, Key.photoSaveMode, Key.photoFormat, Key.photoQuality,
                          Key.videoResolution, Key.videoQuality, Key.proWatermark]

    var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) } }
    var rawPreference: RAWPairPreference { didSet { defaults.set(rawPreference.rawValue, forKey: Key.rawPreference) } }
    var photoSaveMode: PhotoSaveMode { didSet { defaults.set(photoSaveMode.rawValue, forKey: Key.photoSaveMode) } }
    var photoFormat: PhotoExportFormat { didSet { defaults.set(photoFormat.rawValue, forKey: Key.photoFormat) } }
    var photoQuality: Double {
        didSet {
            let clamped = Self.clampQuality(photoQuality)
            if clamped != photoQuality { photoQuality = clamped; return }
            defaults.set(photoQuality, forKey: Key.photoQuality)
        }
    }
    var videoResolution: VideoResolution { didSet { defaults.set(videoResolution.rawValue, forKey: Key.videoResolution) } }
    var videoQuality: VideoQuality { didSet { defaults.set(videoQuality.rawValue, forKey: Key.videoQuality) } }
    var proWatermark: ProWatermarkMode { didSet { defaults.set(proWatermark.rawValue, forKey: Key.proWatermark) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        #if DEBUG
        // UI-тесты: `-AQUA_RESET_SETTINGS 1` — настройки по умолчанию (Edit Existing, оставленный ручной
        // проверкой, иначе ломает сценарии экспорта).
        if defaults.bool(forKey: "AQUA_RESET_SETTINGS") {
            for key in Self.allKeys { defaults.removeObject(forKey: key) }
        }
        #endif
        appearance = Self.stored(defaults.string(forKey: Key.appearance), .system)
        rawPreference = Self.stored(defaults.string(forKey: Key.rawPreference), .jpeg)
        photoSaveMode = Self.stored(defaults.string(forKey: Key.photoSaveMode), .saveNew)
        let format: PhotoExportFormat = Self.stored(defaults.string(forKey: Key.photoFormat), .jpeg)
        // HEIF, выбранный на устройстве, где его нет (часть симуляторов), — JPEG.
        photoFormat = PhotoExportFormat.available.contains(format) ? format : .jpeg
        photoQuality = defaults.object(forKey: Key.photoQuality) == nil
            ? PhotoExportSettings.defaultQuality : Self.clampQuality(defaults.double(forKey: Key.photoQuality))
        videoResolution = Self.stored(defaults.string(forKey: Key.videoResolution), .original)
        videoQuality = Self.stored(defaults.string(forKey: Key.videoQuality), .high)
        proWatermark = Self.stored(defaults.string(forKey: Key.proWatermark), .off)
    }

    private nonisolated static func stored<T: RawRepresentable>(_ raw: String?, _ fallback: T) -> T where T.RawValue == String {
        guard let raw, let value = T(rawValue: raw) else { return fallback }
        return value
    }

    static func clampQuality(_ value: Double) -> Double {
        let range = PhotoExportSettings.qualityRange
        return (min(max(value, range.lowerBound), range.upperBound) * 100).rounded() / 100
    }

    /// Значения S13 по умолчанию для фото.
    var photoExportSettings: PhotoExportSettings {
        PhotoExportSettings(format: photoFormat, quality: photoQuality)
    }
}
