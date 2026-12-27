import SwiftUI

/// Шрифты (docs/design/plan.md, раздел 3). Слова — системный SF Pro; цифры и несколько заголовков — Barlow /
/// Barlow Semi Condensed (SIL OFL 1.1, `App/Resources/Fonts/OFL.txt`, регистрация — `UIAppFonts` в Info.plist).
/// Все кастомные размеры масштабируются Dynamic Type через `Font.custom(_:size:relativeTo:)`.
enum Typography {
    private static let barlow = "Barlow-SemiBold"
    private static let condensed = "BarlowSemiCondensed-SemiBold"
    private static let condensedMedium = "BarlowSemiCondensed-Medium"

    /// Заголовки S02, Get Pro, Saved to Photos, пустые состояния.
    static func display(_ size: CGFloat = 34) -> Font { .custom(barlow, size: size, relativeTo: .largeTitle) }
    /// Название в шапке.
    static let appName = Font.custom(barlow, size: 19, relativeTo: .headline)
    /// Значение ползунка «0.82», «+12°» — табличные цифры, не прыгают при движении.
    static let value = Font.custom(condensed, size: 28, relativeTo: .title2).monospacedDigit()
    /// Цена тарифа.
    static let price = Font.custom(barlow, size: 28, relativeTo: .title2).monospacedDigit()
    /// Проценты полноэкранного прогресса.
    static let progress = Font.custom(barlow, size: 56, relativeTo: .largeTitle).monospacedDigit()
    /// Таймкод, размер файла, «4 of 12».
    static func data(_ size: CGFloat = 15) -> Font {
        .custom(condensedMedium, size: size, relativeTo: size < 14 ? .caption : .subheadline).monospacedDigit()
    }

    static let title = Font.headline
    static let body = Font.body
    static let callout = Font.callout
    static let footnote = Font.footnote
    static let caption = Font.caption.weight(.medium)
    /// Заголовок группы в листах: sentence case, полужирный, основной цвет (не серый капс).
    static let groupHeader = Font.subheadline.weight(.semibold)
}
