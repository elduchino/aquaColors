import SwiftUI

/// Шапка приложения (тёмная полоса), одинаковая на S06 и S08 (Приложение Б): слева «?» и шестерёнка,
/// по центру название, справа экспорт (загрузка) и сетка. Действия правых иконок задаёт экран.
struct AppHeader: View {
    struct Item {
        var systemImage: String
        var label: LocalizedStringKey
        var identifier: String
        var isEnabled = true
        var action: () -> Void
    }

    let trailing: [Item]
    /// «?»: в галерее — меню S15, в редакторе — помощь S18 (D18).
    var onHelp: () -> Void
    /// Шестерёнка — настройки S16.
    var onSettings: () -> Void
    /// Оболочка — полоса Deep (в обеих темах), редактор — Mask.
    var background: Color = Palette.header
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            // При размерах Accessibility название уступает место кнопкам (VoiceOver читает его всегда).
            Text(verbatim: AppInfo.displayName)
                .font(Typography.appName)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .padding(.horizontal, 96)
                .opacity(typeSize.isAccessibilitySize ? 0 : 1)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                icon(Item(systemImage: "questionmark.circle", label: "header.help", identifier: "header.help") { onHelp() })
                icon(Item(systemImage: "gearshape", label: "header.settings", identifier: "header.settings") { onSettings() })
                Spacer(minLength: 0)
                ForEach(trailing.indices, id: \.self) { icon(trailing[$0]) }
            }
        }
        .frame(height: Size.touch)
        .padding(.horizontal, Spacing.xxs)
        .background(background.ignoresSafeArea(edges: .top))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, .dark)
    }

    private func icon(_ item: Item) -> some View {
        Button(action: item.action) {
            Image(systemName: item.systemImage)
                .font(.system(size: Size.icon, weight: .regular))
                .frame(width: Size.touch, height: Size.touch)
                .contentShape(Rectangle())
        }
        .foregroundStyle(item.isEnabled ? Color.white : Color.white.opacity(0.35))
        .disabled(!item.isEnabled)
        .accessibilityLabel(Text(item.label))
        .accessibilityIdentifier(item.identifier)
    }
}
