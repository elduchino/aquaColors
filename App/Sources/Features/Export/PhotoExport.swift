import AquaEngine
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Формат экспорта фото (S13). HEIF показывается, только если система умеет его кодировать.
enum PhotoExportFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case jpeg
    case heif
    case png

    var id: String { rawValue }

    var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .heif: .heic
        case .png: .png
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .heif: "heic"
        case .png: "png"
        }
    }

    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .heif: "HEIF"
        case .png: "PNG"
        }
    }

    var isLossy: Bool { self != .png }

    /// Форматы, которые умеет кодировать `CGImageDestination` на этом устройстве (на части симуляторов HEIF нет).
    static var available: [PhotoExportFormat] {
        let types = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return allCases.filter { types.contains($0.type.identifier) }
    }
}

/// Параметры экспорта фото. Качество — пока константа 0.90 (настройка S16 — этап 6), диапазон 0.50–1.00.
struct PhotoExportSettings: Codable, Equatable, Sendable {
    static let defaultQuality = 0.9
    static let qualityRange = 0.5...1.0

    var format: PhotoExportFormat = .jpeg
    var quality = PhotoExportSettings.defaultQuality
}

enum PhotoExportError: LocalizedError {
    case render
    case encode

    var errorDescription: String? { String(localized: "export.error.render") }
}

/// Экспорт фото: полный размер, тот же конвейер, что у превью (`Pipeline` + `Analysis`), знак Free,
/// рендер общим `CIContext` в Display P3; метаданные исходника (EXIF, GPS, TIFF, IPTC, дата съёмки) копируются,
/// ориентация нормализуется (пиксели уже повёрнуты, тег = 1). RAW-исходник пишется в выбранный формат.
enum PhotoExporter {
    /// Кадр результата полного размера.
    static func render(_ photo: LoadedPhoto, params: Params, analysis: Analysis, watermark: Watermark?) -> CIImage {
        let result = Pipeline().apply(params, analysis: analysis, to: photo.image).cropped(to: photo.image.extent)
        return watermark?.apply(to: result) ?? result
    }

    /// Рендер и запись файла. Блокирует (полный кадр 27 МП ≈ 108 МБ растра) — вызывать не на главном потоке,
    /// внутри `autoreleasepool`.
    static func write(_ image: CIImage, sourceProperties: [String: Any], settings: PhotoExportSettings, to url: URL) throws {
        let extent = image.extent.integral
        guard let cgImage = RenderContext.shared.createCGImage(image, from: extent, format: .RGBA8,
                                                               colorSpace: RenderContext.displayP3) else {
            throw PhotoExportError.render
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, settings.format.type.identifier as CFString, 1, nil) else {
            throw PhotoExportError.encode
        }
        let properties = exportProperties(source: sourceProperties, size: extent.size, settings: settings)
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw PhotoExportError.encode
        }
    }

    /// Словари, которые переносятся из исходника. Maker* (служебные данные камеры, в том числе HDR-карты iPhone,
    /// которых в результате нет) и DNG/RAW-словари не переносятся.
    static var copiedDictionaries: [String] {
        [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary,
         kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary].map { $0 as String }
    }

    /// Свойства результата: метаданные исходника, размер, ориентация 1, качество. Дата съёмки (`DateTimeOriginal`)
    /// остаётся датой исходника.
    static func exportProperties(source: [String: Any], size: CGSize, settings: PhotoExportSettings) -> [String: Any] {
        var properties: [String: Any] = [:]
        for key in copiedDictionaries {
            if let dictionary = source[key] as? [String: Any] { properties[key] = dictionary }
        }
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            tiff[kCGImagePropertyTIFFSoftware as String] = AppInfo.displayName
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        } else {
            properties[kCGImagePropertyTIFFDictionary as String] = [
                kCGImagePropertyTIFFOrientation as String: 1,
                kCGImagePropertyTIFFSoftware as String: AppInfo.displayName,
            ]
        }
        var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = Int(size.width)
        exif[kCGImagePropertyExifPixelYDimension as String] = Int(size.height)
        // Профиль — Display P3 (встроен в файл), а не sRGB: «uncalibrated», как у снимков iPhone.
        exif[kCGImagePropertyExifColorSpace as String] = 0xFFFF
        // Координаты области объекта — в системе исходной ориентации; после поворота неверны.
        exif.removeValue(forKey: kCGImagePropertyExifSubjectArea as String)
        properties[kCGImagePropertyExifDictionary as String] = exif
        if settings.format.isLossy {
            properties[kCGImageDestinationLossyCompressionQuality as String] = min(max(settings.quality, 0.5), 1)
        }
        return properties
    }

    // MARK: Оценка размера файла

    /// Длинная сторона пробной копии для оценки размера.
    static let estimateLongSide: CGFloat = 2048

    /// Показатель степени: байты растут медленнее числа пикселей (на уменьшенной копии больше деталей на пиксель).
    /// Подобран на кадрах владельца (GoPro 27 МП и iPhone 7.6 МП): ошибка ≤ 30 %.
    static func sizeExponent(_ format: PhotoExportFormat) -> Double {
        format == .heif ? 0.78 : 0.8
    }

    /// Пробная копия для оценки: оригинал, уменьшенный до 2048 px, через тот же конвейер и знак (радиусы фильтров —
    /// в долях кадра, поэтому вид тот же). Растр — один раз; смена формата только перекодирует его.
    /// Блокирует — не на главном потоке.
    static func estimateSample(_ photo: LoadedPhoto, params: Params, analysis: Analysis, watermark: Watermark?) -> CGImage? {
        let extent = photo.image.extent
        let scale = min(1, estimateLongSide / max(extent.width, extent.height))
        let small = PhotoRenderer.rasterized(photo.image, scale: scale, format: .RGBAh, colorSpace: RenderContext.linearP3)
        var result = Pipeline().apply(params, analysis: analysis, to: small).cropped(to: small.extent)
        result = watermark?.apply(to: result) ?? result
        return RenderContext.shared.createCGImage(result, from: small.extent, format: .RGBA8, colorSpace: RenderContext.displayP3)
    }

    /// Оценка: закодировать пробную копию с теми же настройками и пересчитать на полный размер.
    static func estimatedBytes(sample: CGImage, fullSize: CGSize, settings: PhotoExportSettings) -> Int64? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, settings.format.type.identifier as CFString, 1, nil) else {
            return nil
        }
        var options: [String: Any] = [:]
        if settings.format.isLossy { options[kCGImageDestinationLossyCompressionQuality as String] = settings.quality }
        CGImageDestinationAddImage(destination, sample, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let ratio = max(1, Double(fullSize.width * fullSize.height) / Double(sample.width * sample.height))
        return Int64((Double(data.length) * pow(ratio, sizeExponent(settings.format))).rounded())
    }
}

/// «≈ 4.2 MB».
enum FileSizeText {
    static func approximate(_ bytes: Int64) -> String {
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "≈ \(formatted)"
    }
}
