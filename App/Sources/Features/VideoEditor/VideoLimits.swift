import Foundation

/// Лимит MVP (ТЗ, разд. 14): видео до 10 минут и до 4K. Длиннее или больше — понятное сообщение при открытии
/// и пропуск с причиной в пачке (обрезки в 1.0 нет).
enum VideoLimits {
    static let maxDuration: Double = 10 * 60
    /// 4K: 4096 × 2160 (DCI) по длинной и короткой стороне, с допуском на округление.
    static let maxLongSide: Double = 4096
    static let maxShortSide: Double = 2160

    enum Violation: Equatable, Sendable {
        case tooLong
        case tooLarge
    }

    static func check(duration: Double, width: Double, height: Double) -> Violation? {
        if duration > maxDuration + 0.5 { return .tooLong }
        if max(width, height) > maxLongSide || min(width, height) > maxShortSide { return .tooLarge }
        return nil
    }
}

/// Ошибка открытия ролика сверх лимита — текст для экрана редактора.
struct VideoLimitError: LocalizedError, Equatable {
    let violation: VideoLimits.Violation

    var errorDescription: String? {
        switch violation {
        case .tooLong: String(localized: "video.limit.tooLong")
        case .tooLarge: String(localized: "video.limit.tooLarge")
        }
    }
}
