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
    var onStub: (StubFeature) -> Void

    /// Иконки не растут с Dynamic Type сверх этого размера — шапка не ломается на крупном шрифте.
    private static let iconSize: CGFloat = 20

    var body: some View {
        ZStack {
            Text(verbatim: AppInfo.displayName)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(.white)
                .padding(.horizontal, 100)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                icon(Item(systemImage: "questionmark.circle", label: "header.help", identifier: "header.help") { onStub(.help) })
                icon(Item(systemImage: "gearshape", label: "header.settings", identifier: "header.settings") { onStub(.settings) })
                Spacer(minLength: 0)
                ForEach(trailing.indices, id: \.self) { icon(trailing[$0]) }
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 4)
        .background(Color.headerBackground)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, .dark)
    }

    private func icon(_ item: Item) -> some View {
        Button(action: item.action) {
            Image(systemName: item.systemImage)
                .font(.system(size: Self.iconSize, weight: .regular))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(item.isEnabled ? Color.white : Color.white.opacity(0.35))
        .disabled(!item.isEnabled)
        .accessibilityLabel(Text(item.label))
        .accessibilityIdentifier(item.identifier)
    }
}

extension Color {
    /// Тёмная полоса шапки (ТЗ, разд. 6).
    static let headerBackground = Color(red: 0.07, green: 0.08, blue: 0.10)
}

/// Функции следующих этапов: кнопки на месте по макету ТЗ, тап открывает лист-заглушку.
enum StubFeature: String, Identifiable {
    case help
    case settings
    case presets
    case export
    case batch

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .help: "stub.help"
        case .settings: "stub.settings"
        case .presets: "stub.presets"
        case .export: "stub.export"
        case .batch: "stub.batch"
        }
    }
}

/// Временный лист «Coming in a later build».
struct StubSheet: View {
    let feature: StubFeature
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(feature.title).font(.title2.bold())
            Text("stub.message").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text("stub.ok").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("stub.ok")
        }
        .padding(24)
        .presentationDetents([.height(240)])
    }
}
