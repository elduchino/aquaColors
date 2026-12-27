@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import Foundation
import UIKit

/// Разрешение экспорта видео (S13). Выше исходного нельзя — недоступные варианты скрыты.
enum VideoResolution: String, CaseIterable, Codable, Identifiable, Sendable {
    case original
    case p1080
    case p720

    var id: String { rawValue }

    /// Короткая сторона результата; `nil` — как у исходника.
    var maxShortSide: Double? {
        switch self {
        case .original: nil
        case .p1080: 1080
        case .p720: 720
        }
    }

    /// Варианты для ролика с такой короткой стороной: Original всегда, 1080p и 720p — только если меньше исходной.
    static func options(shortSide: Double) -> [VideoResolution] {
        allCases.filter { option in option.maxShortSide.map { $0 < shortSide } ?? true }
    }

    /// Для пачки: короткая сторона не больше выбранной, но не выше исходной у каждого ролика.
    func effectiveMaxShortSide(shortSide: Double) -> Double? {
        guard let side = maxShortSide, side < shortSide else { return nil }
        return side
    }
}

/// Сведения о ролике для оценки размера (битрейт × длительность).
struct VideoFacts: Codable, Equatable, Sendable {
    var width: Double
    var height: Double
    var duration: Double
    var videoBitrate: Double
    var audioBitrate: Double
    var isHDR: Bool

    var shortSide: Double { min(width, height) }

    static func load(_ asset: AVAsset) async throws -> VideoFacts {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        let geometry = try await VideoCompositionFactory.Geometry.load(track)
        let rate = try await track.load(.estimatedDataRate)
        let duration = try await asset.load(.duration).seconds
        var audio = 0.0
        for audioTrack in try await asset.loadTracks(withMediaType: .audio) {
            audio += Double(try await audioTrack.load(.estimatedDataRate))
        }
        let display = geometry.displaySize
        return VideoFacts(width: display.width, height: display.height, duration: duration, videoBitrate: Double(rate),
                          audioBitrate: audio, isHDR: try await VideoCompositionFactory.isHDR(track))
    }

    /// Оценка размера файла: битрейт (пропорционально пикселям) × длительность + звук.
    func estimatedBytes(_ resolution: VideoResolution, factor: Double = 1) -> Int64 {
        var ratio = 1.0
        if let side = resolution.effectiveMaxShortSide(shortSide: shortSide) {
            let k = side / shortSide
            ratio = k * k
        }
        return VideoExporter.estimatedBytes(sourceVideoBitrate: videoBitrate, audioBitrate: audioBitrate, duration: duration,
                                            factor: factor, pixelRatio: ratio)
    }
}

/// Рендер одного файла во временную папку (без сохранения в «Фото»). Общий для экспорта из редактора и пачки.
enum MediaExport {
    /// Фото: полный размер, тот же конвейер, что у превью, знак Free. Работа — вне главного потока,
    /// в своём `autoreleasepool` (растр 27 МП не задерживается).
    static func writePhoto(
        _ photo: LoadedPhoto, params: Params, analysis: Analysis, watermark: Watermark?, settings: PhotoExportSettings,
        to url: URL
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let clock = ContinuousClock(), start = clock.now
            try autoreleasepool {
                let image = PhotoExporter.render(photo, params: params, analysis: analysis, watermark: watermark)
                try PhotoExporter.write(image, sourceProperties: photo.properties, settings: settings, to: url)
            }
            let ms = (clock.now - start) / .milliseconds(1)
            let size = photo.pixelSize, footprint = LaunchMetrics.footprintMB()
            MediaSaver.log.info(
                "photo export \(Int(size.width), privacy: .public)×\(Int(size.height), privacy: .public) \(settings.format.rawValue, privacy: .public): \(ms, format: .fixed(precision: 0)) ms, footprint \(footprint, format: .fixed(precision: 0)) MB")
        }.value
    }

    /// Видео: `VideoExporter` (кодек, звук, метаданные как у исходника), разрешение и качество по выбору, знак Free.
    /// Отмена задачи — отмена экспорта (флагом), временный файл удаляется.
    static func writeVideo(
        asset: AVAsset, state: VideoRenderState, resolution: VideoResolution, bitrateFactor: Double = 1, facts: VideoFacts,
        to url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var exporter = VideoExporter()
        exporter.maxShortSide = resolution.effectiveMaxShortSide(shortSide: facts.shortSide)
        // Quality (S16 / S13): High — битрейт исходника, Medium — ×0.6.
        exporter.bitrateFactor = bitrateFactor
        let clock = ContinuousClock(), start = clock.now
        _ = try await exporter.export(asset: asset, state: state, to: url, fileType: fileType(for: url), progress: progress)
        let seconds = (clock.now - start) / .seconds(1), footprint = LaunchMetrics.footprintMB()
        MediaSaver.log.info(
            "video export \(Int(facts.width), privacy: .public)×\(Int(facts.height), privacy: .public) \(facts.duration, format: .fixed(precision: 1)) s → \(resolution.rawValue, privacy: .public): \(seconds, format: .fixed(precision: 1)) s, footprint \(footprint, format: .fixed(precision: 0)) MB")
    }

    /// Контейнер видео: MOV → MOV, остальное → MP4 (D4).
    static func videoExtension(for asset: AVAsset) -> String {
        ((asset as? AVURLAsset)?.url.pathExtension.lowercased() == "mov") ? "mov" : "mp4"
    }

    static func fileType(for url: URL) -> AVFileType {
        url.pathExtension.lowercased() == "mov" ? .mov : .mp4
    }
}
