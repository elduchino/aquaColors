import AquaEngine
import Foundation
import Observation
import SwiftUI

/// Действие, которое у Free может быть ограничено (матрица Free / Pro, ТЗ разд. 12; D2).
enum ProAction: Equatable, Sendable {
    case exportPhoto
    case exportVideo
    /// Добавить свой пресет (Add Preset, Duplicate), когда своих уже `existing`.
    case addPreset(existing: Int)
    /// Пачка S12: сколько фото и видео выбрано.
    case batch(photos: Int, videos: Int)
}

/// Почему показан paywall — заголовок заглушки (и источник для аналитики этапа 6).
enum PaywallReason: String, Identifiable, Sendable {
    case videoExport
    case presetLimit
    case batchSize
    case batchVideo
    case watermark

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .videoExport: "paywall.reason.videoExport"
        case .presetLimit: "paywall.reason.presetLimit"
        case .batchSize: "paywall.reason.batchSize"
        case .batchVideo: "paywall.reason.batchVideo"
        case .watermark: "paywall.reason.watermark"
        }
    }
}

enum ProDecision: Equatable, Sendable {
    case allowed
    case paywall(PaywallReason)
}

/// Единственная точка проверки Pro: `isPro` и правила матрицы ТЗ. Экраны спрашивают только её.
/// Этап 6 заменит источник `isPro` на StoreKit (`Transaction.currentEntitlements`).
///
/// Отладка (только Debug-сборка): переменная окружения `AQUA_PRO=1`
/// (`SIMCTL_CHILD_AQUA_PRO=1 xcrun simctl launch …`) или аргумент запуска `-AQUA_PRO 1`. По умолчанию Free.
@MainActor
@Observable
final class ProAccess {
    static let shared = ProAccess()

    /// Своих пресетов у Free.
    static let freeCustomPresetLimit = 3
    /// Файлов в пачке у Free (только фото).
    static let freeBatchLimit = 5

    var isPro: Bool

    init(isPro: Bool? = nil) {
        self.isPro = isPro ?? Self.debugOverride()
    }

    /// Переключатель для отладки: в Release всегда Free до этапа 6.
    nonisolated static func debugOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> Bool {
        #if DEBUG
        if environment["AQUA_PRO"] == "1" { return true }
        // `-AQUA_PRO 1` в аргументах запуска попадает в домен аргументов UserDefaults.
        return defaults.bool(forKey: "AQUA_PRO")
        #else
        return false
        #endif
    }

    func check(_ action: ProAction) -> ProDecision {
        guard !isPro else { return .allowed }
        switch action {
        case .exportPhoto:
            // Free: экспорт фото без лимита, но со знаком (`watermark`).
            return .allowed
        case .exportVideo:
            return .paywall(.videoExport)
        case .addPreset(let existing):
            return existing >= Self.freeCustomPresetLimit ? .paywall(.presetLimit) : .allowed
        case .batch(let photos, let videos):
            // D2: видео в пачке и больше 5 файлов — Pro.
            if videos > 0 { return .paywall(.batchVideo) }
            return photos > Self.freeBatchLimit ? .paywall(.batchSize) : .allowed
        }
    }

    /// Знак на экспорте фото и видео (и на превью — «показывает, что будет на экспорте»). У Pro — нет.
    var watermark: Watermark? { isPro ? nil : Self.freeWatermark }

    static let freeWatermark = Watermark(text: AppInfo.displayName)
}

/// Заглушка paywall S17 до этапа 6: причина, «Pro is coming in a later build», Cancel.
struct PaywallStubSheet: View {
    let reason: PaywallReason
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "crown.fill")
                .font(.system(size: 36))
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text("paywall.title").font(.title2.bold()).multilineTextAlignment(.center)
            Text(reason.title).font(.headline).multilineTextAlignment(.center)
            Text("paywall.stub").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text("common.cancel").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("paywall.cancel")
        }
        .padding(24)
        .presentationDetents([.height(320)])
        .accessibilityIdentifier("paywall")
    }
}
