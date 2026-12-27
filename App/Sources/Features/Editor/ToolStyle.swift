import AquaEngine
import SwiftUI

/// Подписи и идентификаторы ленты; глифы — `ToolGlyph` (DesignSystem).
extension ToolSlot {
    var title: LocalizedStringKey {
        switch self {
        case .magicWand: "tool.magicWand"
        case .tool(let tool): tool.title
        }
    }

    var identifier: String {
        switch self {
        case .magicWand: "tool.magicWand"
        case .tool(let tool): "tool.\(tool.rawValue)"
        }
    }
}

extension Tool {
    var title: LocalizedStringKey {
        switch self {
        case .colorCorrection: "tool.colorCorrection"
        case .saturation: "tool.saturation"
        case .hue: "tool.hue"
        case .brightness: "tool.brightness"
        case .sharpness: "tool.sharpness"
        case .contrast: "tool.contrast"
        case .exposure: "tool.exposure"
        case .highlights: "tool.highlights"
        case .shadows: "tool.shadows"
        case .blackPoint: "tool.blackPoint"
        case .vignette: "tool.vignette"
        }
    }

    /// Название строкой (для UIKit: подпись `UISlider` для VoiceOver).
    var titleText: String { String(localized: String.LocalizationValue("tool.\(rawValue)")) }

    /// Ползунок симметричен относительно нуля — значение показывается со знаком.
    var isSigned: Bool { range.lowerBound < 0 }
}

/// Числовое значение рядом с ползунком и для VoiceOver: Hue — в градусах, Exposure — в EV.
enum ToolValueFormat {
    static func display(_ value: Double, for tool: Tool) -> String {
        switch tool {
        case .hue:
            let degrees = Int(value.rounded())
            return (degrees > 0 ? "+" : "") + "\(degrees)°"
        case .exposure:
            return String(format: "%+.2f EV", value)
        default:
            return tool.isSigned && value != 0 ? String(format: "%+.2f", value) : String(format: "%.2f", value)
        }
    }

    /// Текст для `accessibilityValue`: число и единица.
    static func accessibility(_ value: Double, for tool: Tool) -> String {
        switch tool {
        case .hue:
            String(localized: "value.degrees \(Int(value.rounded()))")
        case .exposure:
            String(localized: "value.ev \(String(format: "%.2f", value))")
        default:
            String(format: "%.2f", value)
        }
    }
}
