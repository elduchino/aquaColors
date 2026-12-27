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
    /// Экспорт без водяного знака («Remove the watermark» в S13 / S14).
    case removeWatermark
    /// Get Pro (S15, S16): просто открыть paywall.
    case getPro
}

/// Почему показан paywall: источник (аналитика этапа 7) и строка под заголовком S17.
enum PaywallReason: String, Identifiable, Sendable {
    case videoExport
    case presetLimit
    case batchSize
    case batchVideo
    case watermark
    /// Get Pro из меню S15 или настроек S16.
    case menu
    /// S04: мягкий paywall при первом запуске.
    case onboarding

    var id: String { rawValue }

    /// Подзаголовок S17; у меню и S04 — без причины.
    var title: LocalizedStringKey? {
        switch self {
        case .videoExport: "paywall.reason.videoExport"
        case .presetLimit: "paywall.reason.presetLimit"
        case .batchSize: "paywall.reason.batchSize"
        case .batchVideo: "paywall.reason.batchVideo"
        case .watermark: "paywall.reason.watermark"
        case .menu, .onboarding: nil
        }
    }
}

enum ProDecision: Equatable, Sendable {
    case allowed
    case paywall(PaywallReason)
}

/// Запрос показать paywall S17 из гейта. После закрытия экрана `ProAccess.paywallClosed(_:)` выполняет
/// отложенное действие, если покупка его открыла (поток C).
struct PaywallRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let reason: PaywallReason
}

/// Единственная точка проверки Pro: `isPro`, правила матрицы ТЗ и возврат к действию после покупки.
/// Экраны спрашивают только её и ничего не знают о StoreKit.
///
/// Источник `isPro` — StoreKit 2 (`PurchaseStore` выставляет `isEntitled` по `Transaction.currentEntitlements`
/// и `Transaction.updates`): покупка, возврат денег и отзыв меняют `isPro` без перезапуска.
///
/// Отладка (только Debug-сборка, сильнее StoreKit): переменная окружения `AQUA_PRO=1`
/// (`SIMCTL_CHILD_AQUA_PRO=1 xcrun simctl launch …`) или аргумент запуска `-AQUA_PRO 1`.
@MainActor
@Observable
final class ProAccess {
    static let shared = ProAccess()

    /// Своих пресетов у Free.
    static let freeCustomPresetLimit = 3
    /// Файлов в пачке у Free (только фото).
    static let freeBatchLimit = 5

    /// Есть действующая покупка Pro Lifetime (выставляет `PurchaseStore`).
    var isEntitled = false
    /// Тесты: значение задано явно (StoreKit и Debug-переключатель не учитываются).
    @ObservationIgnored private let forced: Bool?
    @ObservationIgnored private let debugPro: Bool
    @ObservationIgnored private let settings: AppSettings?
    /// Отложенные действия гейтов: выполняются ровно один раз после закрытия paywall, если стали разрешены.
    @ObservationIgnored private var pending: [UUID: (action: ProAction, perform: @MainActor () -> Void)] = [:]

    init(isPro: Bool? = nil, settings: AppSettings? = nil) {
        forced = isPro
        debugPro = isPro == nil ? Self.debugOverride() : false
        self.settings = isPro == nil ? (settings ?? .shared) : settings
    }

    var isPro: Bool { forced ?? (debugPro || isEntitled) }

    /// Debug-переключатель Pro: в Release всегда `false`.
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
        case .removeWatermark:
            return .paywall(.watermark)
        case .getPro:
            return .paywall(.menu)
        }
    }

    /// Гейт с продолжением (поток C): разрешено — `perform` сразу, иначе — запрос paywall, а `perform`
    /// откладывается до `paywallClosed(_:)` и выполняется, только если после покупки действие разрешено.
    @discardableResult
    func gate(_ action: ProAction, perform: @escaping @MainActor () -> Void) -> PaywallRequest? {
        switch check(action) {
        case .allowed:
            perform()
            return nil
        case .paywall(let reason):
            let request = PaywallRequest(reason: reason)
            pending[request.id] = (action, perform)
            return request
        }
    }

    /// Paywall закрыт (крестик, жест, Continue после «You are Pro»). Отложенное действие выполняется ровно
    /// один раз, если оно теперь разрешено; иначе (отмена, ошибка) забывается — правки не трогаются.
    func paywallClosed(_ request: PaywallRequest) {
        guard let entry = pending.removeValue(forKey: request.id) else { return }
        if check(entry.action) == .allowed { entry.perform() }
    }

    /// Ждёт ли запрос продолжения (тесты).
    func hasPendingAction(_ request: PaywallRequest) -> Bool { pending[request.id] != nil }

    /// Знак на экспорте фото и видео (и на превью — «показывает, что будет на экспорте»).
    /// Free — всегда имя приложения; Pro — по настройке S16 (по умолчанию Off).
    var watermark: Watermark? {
        guard isPro else { return Self.freeWatermark }
        return settings?.proWatermark == .appName ? Self.freeWatermark : nil
    }

    static let freeWatermark = Watermark(text: AppInfo.displayName)
}
