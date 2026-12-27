import SwiftUI
import UIKit

/// Цвета дизайн-системы (docs/design/plan.md, раздел 2). Экраны берут цвета только отсюда.
///
/// Базовая палитра: Deep (глубина), Murk (вода «до»), Clownfish («после» и действие), Sunlit (предупреждение),
/// Slate (подводная доска), Mask (стекло маски — чёрный под кадром). Оболочка (галерея, листы, настройки)
/// следует теме; редактор всегда тёмный и нейтральный (окружение не должно менять оценку цвета кадра).
enum Palette {
    // MARK: Базовая палитра

    static let deep = Color(hex: 0x0B2433)
    static let murk = Color(hex: 0x5F9C8E)
    static let clownfish = Color(hex: 0xF05A19)
    static let sunlit = Color(hex: 0xFFB547)
    static let sunlitInk = Color(hex: 0x8A4B00)
    static let slate = Color(hex: 0xE8EEF0)
    static let mask = Color.black

    // Нейтрали редактора и синие нейтрали оболочки.
    static let graphite1 = Color(hex: 0x1A1C1E)
    static let graphite2 = Color(hex: 0x2A2D30)
    static let graphite3 = Color(hex: 0xA3AAB0)
    static let deep2 = Color(hex: 0x133447)
    static let deep3 = Color(hex: 0x1C4257)
    static let deepInk2 = Color(hex: 0x4D6370)
    static let deepMist = Color(hex: 0x9FB3BF)
    static let raisedLight = Color(hex: 0xD5DEE2)

    /// Спектр глубины: красный возвращается последним. Только дорожка Color Correction, кольцо Magic Wand,
    /// прогресс анализа.
    static let spectrum: [Color] = [murk, Color(hex: 0x8DBF6A), Color(hex: 0xF2C744), Color(hex: 0xFFA53C), clownfish]

    // MARK: Роли оболочки (светлая / тёмная)

    static let background = Color(light: 0xFFFFFF, dark: 0x0B2433)
    static let surface = Color(light: 0xE8EEF0, dark: 0x133447)
    static let raised = Color(light: 0xD5DEE2, dark: 0x1C4257)
    static let ink = Color(light: 0x0B2433, dark: 0xFFFFFF)
    static let ink2 = Color(light: 0x4D6370, dark: 0x9FB3BF)
    static let warning = Color(light: 0x8A4B00, dark: 0xFFB547)
    static let hairline = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor.white.withAlphaComponent(0.12) : UIColor(hex: 0x0B2433).withAlphaComponent(0.12) })
    /// Шапка: полоса Deep в обеих темах (ТЗ: тёмная полоса).
    static let header = deep

    // MARK: Роли действия

    /// Заливка главной кнопки и знаков выбора. Оранжевым текстом не пишем (контраст на белом 3.4 : 1).
    static let accent = clownfish
    /// Подпись на оранжевой заливке (4.7 : 1).
    static let onAccent = deep
    static let destructive = Color(.systemRed)
    /// «До» и «после» — у split, меток и точек.
    static let before = murk
    static let after = clownfish

    // MARK: Редактор (всегда тёмный)

    enum Editor {
        static let background = Palette.mask
        static let panel = Palette.graphite1
        static let raised = Palette.graphite2
        static let ink = Color.white
        static let ink2 = Palette.graphite3
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    /// Цвет со светлой и тёмной версией (оболочка следует теме S16 / системы).
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
