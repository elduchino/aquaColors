import AquaEngine
import SwiftUI

/// Внешний вид иконок ленты: цветной круг + символ SF Symbols + подпись (цвет — не единственное отличие).
extension ToolSlot {
    var title: LocalizedStringKey {
        switch self {
        case .magicWand: "tool.magicWand"
        case .tool(let tool): tool.title
        }
    }

    var symbol: String {
        switch self {
        case .magicWand: "wand.and.stars"
        case .tool(let tool):
            switch tool {
            case .colorCorrection: "camera.filters"
            case .saturation: "drop.fill"
            case .hue: "paintpalette.fill"
            case .brightness: "sun.max.fill"
            case .sharpness: "triangle.fill"
            case .contrast: "circle.lefthalf.filled"
            case .exposure: "plusminus.circle.fill"
            case .highlights: "sun.haze.fill"
            case .shadows: "moon.fill"
            case .blackPoint: "circle.fill"
            case .vignette: "camera.metering.center.weighted"
            }
        }
    }

    var color: Color {
        switch self {
        case .magicWand: Color(red: 0.55, green: 0.36, blue: 0.96)
        case .tool(let tool):
            switch tool {
            case .colorCorrection: Color(red: 0.0, green: 0.62, blue: 0.72)
            case .saturation: Color(red: 0.90, green: 0.30, blue: 0.40)
            case .hue: Color(red: 0.95, green: 0.55, blue: 0.10)
            case .brightness: Color(red: 0.85, green: 0.70, blue: 0.10)
            case .sharpness: Color(red: 0.25, green: 0.55, blue: 0.90)
            case .contrast: Color(red: 0.45, green: 0.45, blue: 0.50)
            case .exposure: Color(red: 0.95, green: 0.45, blue: 0.20)
            case .highlights: Color(red: 0.70, green: 0.60, blue: 0.30)
            case .shadows: Color(red: 0.30, green: 0.35, blue: 0.60)
            case .blackPoint: Color(red: 0.20, green: 0.20, blue: 0.22)
            case .vignette: Color(red: 0.40, green: 0.30, blue: 0.55)
            }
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
