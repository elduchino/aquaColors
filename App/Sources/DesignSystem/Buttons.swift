import SwiftUI

/// Главная кнопка: капсула 54 pt, заливка Clownfish, подпись Deep (как неоновый буй с чёрными буквами).
/// Растёт с Dynamic Type (подпись переносится, а не обрезается).
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(isEnabled ? Palette.onAccent : Palette.ink2)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.xs)
                .frame(maxWidth: .infinity, minHeight: Size.button)
                .background(Capsule().fill(isEnabled ? Palette.accent : Palette.raised))
                .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.08 : 0)))
                .contentShape(Capsule())
                .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
        }
    }
}

/// Вторичная кнопка: капсула 54 pt с контуром цвета текста, без заливки (Share…, Edit another).
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.xs)
                .frame(maxWidth: .infinity, minHeight: Size.button)
                .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: Line.outline))
                .background(Capsule().fill(Palette.ink.opacity(configuration.isPressed ? 0.08 : 0)))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// Текстовая кнопка: без фона, полужирный основной цвет (Restore purchases, Skip, Select more photos). Не синяя.
struct TextButtonStyle: ButtonStyle {
    var color: Color = Palette.ink

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, color: color)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let color: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .fontWeight(.semibold)
                .foregroundStyle(color)
                .frame(minWidth: Size.touch, minHeight: Size.touch)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.55 : (isEnabled ? 1 : 0.4))
        }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

extension ButtonStyle where Self == TextButtonStyle {
    static var text: TextButtonStyle { TextButtonStyle() }
    static func text(_ color: Color) -> TextButtonStyle { TextButtonStyle(color: color) }
}

/// Круглая кнопка-значок поверх кадра или картинки (крестик paywall, mute): 44 pt касания, материал
/// (с Reduce Transparency — сплошной графит).
struct OverlayIconLabel: View {
    let systemImage: String
    var size: CGFloat = 32
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                if reduceTransparency {
                    Circle().fill(Palette.graphite1)
                } else {
                    Circle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                }
            }
            .frame(width: Size.touch, height: Size.touch)
            .contentShape(Rectangle())
    }
}
