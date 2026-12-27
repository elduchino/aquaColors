import Foundation
import Observation
import os
import StoreKit

/// Итог покупки — что показать на S17.
enum PurchaseOutcome: Equatable, Sendable {
    /// «You are Pro», затем возврат к действию.
    case purchased
    /// Пользователь закрыл системный диалог — назад на paywall без сообщений.
    case cancelled
    /// Ask to Buy / подтверждение платежа: покупка придёт позже через `Transaction.updates`.
    case pending
    /// Ошибка или нет сети — человеческий текст и Retry.
    case failed(String)
}

/// Итог Restore Purchases (S17, S16).
enum RestoreOutcome: Equatable, Sendable {
    case restored
    /// Покупок на этом аккаунте App Store нет.
    case nothingToRestore
    case cancelled
    case failed(String)
}

/// Ответ магазина на покупку (без типов StoreKit — чтобы подделка магазина могла его вернуть).
enum StorePurchaseResult: Equatable, Sendable {
    /// Проверенная транзакция, уже `finish()`.
    case success
    case userCancelled
    case pending
    /// Транзакция не прошла проверку подписи.
    case unverified
}

/// Магазин за `PurchaseStore`: настоящий StoreKit 2 (`AppStoreBackend`) или подделка (`FakeStoreBackend`,
/// только Debug: UI-тесты и хост юнит-тестов — чтобы приложение не обращалось к настоящему App Store,
/// который на симуляторе без конфигурации показывает системный вход в Apple Account и вешает прогон).
protocol StoreBackend: Sendable {
    /// Цена Pro Lifetime (`Product.displayPrice`); `nil` — продукта нет в витрине.
    func loadDisplayPrice() async throws -> String?
    func purchase() async throws -> StorePurchaseResult
    /// Есть проверенная транзакция Lifetime без `revocationDate`.
    func hasEntitlement() async -> Bool
    /// Restore: синхронизация с App Store.
    func sync() async throws
    /// Слушатель обновлений транзакций на всё время работы; `onUpdate` — после каждого обновления.
    func listen(onUpdate: @escaping @Sendable () async -> Void) -> Task<Void, Never>?
}

/// Настоящий StoreKit 2. Тесты с `SKTestSession` подставляют `sync` — настоящий `AppStore.sync()` даже в тестовой
/// сессии может показать вход в Apple Account.
struct AppStoreBackend: StoreBackend {
    var syncAction: @Sendable () async throws -> Void = { try await AppStore.sync() }

    private func product() async throws -> Product? {
        try await Product.products(for: [PurchaseStore.lifetimeID]).first
    }

    func loadDisplayPrice() async throws -> String? {
        try await product()?.displayPrice
    }

    func purchase() async throws -> StorePurchaseResult {
        guard let product = try await product() else { throw StoreKitError.notAvailableInStorefront }
        return await Self.map(try await product.purchase())
    }

    /// Результат системного диалога → `StorePurchaseResult` (проверенная транзакция завершается).
    static func map(_ result: Product.PurchaseResult) async -> StorePurchaseResult {
        switch result {
        case .success(.verified(let transaction)):
            await transaction.finish()
            return .success
        case .success(.unverified(_, let error)):
            PurchaseStore.log.error("unverified transaction: \(error.localizedDescription, privacy: .public)")
            return .unverified
        case .userCancelled:
            return .userCancelled
        case .pending:
            return .pending
        @unknown default:
            return .unverified
        }
    }

    func hasEntitlement() async -> Bool {
        var entitled = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, PurchaseStore.grantsPro(transaction) {
                entitled = true
            }
        }
        return entitled
    }

    func sync() async throws {
        try await syncAction()
    }

    /// `Transaction.updates` приходит не на главном потоке: задача создаётся вне `@MainActor`.
    func listen(onUpdate: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        Task.detached(priority: .utility) {
            for await update in Transaction.updates {
                if case .verified(let transaction) = update {
                    await transaction.finish()
                }
                await onUpdate()
            }
        }
    }
}

#if DEBUG
/// Подделка магазина (только Debug): `-AQUA_FAKE_STORE <режим>` в аргументах запуска, и всегда — в хосте юнит-тестов.
/// Режимы: `1` / `purchase` — покупка проходит; `cancel`, `pending`, `fail` — соответствующий итог;
/// `noprice` — цена не загружается (Retry). Покупка живёт до конца процесса; Restore находит её же.
/// Цена — фиктивная строка подделки, не цена продукта (настоящая — только из StoreKit).
final class FakeStoreBackend: StoreBackend, @unchecked Sendable {
    enum Mode: String, Sendable { case purchase, cancel, pending, fail, noprice }

    static let fakePrice = "$0.00 (fake store)"
    let mode: Mode
    private let lock = NSLock()
    private var entitled = false

    init(mode: Mode = .purchase) { self.mode = mode }

    /// Режим из аргументов запуска или окружения; `nil` — подделка не включена.
    static func requestedMode(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> Mode? {
        let raw = environment["AQUA_FAKE_STORE"] ?? defaults.string(forKey: "AQUA_FAKE_STORE")
        guard let raw, !raw.isEmpty, raw != "0" else { return nil }
        return Mode(rawValue: raw) ?? .purchase
    }

    /// Процесс — хост юнит-тестов (XCTest загружен в приложение).
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    func loadDisplayPrice() async throws -> String? {
        if mode == .noprice { throw StoreKitError.networkError(URLError(.notConnectedToInternet)) }
        return Self.fakePrice
    }

    func purchase() async throws -> StorePurchaseResult {
        try await Task.sleep(for: .milliseconds(300))
        switch mode {
        case .purchase:
            lock.withLock { entitled = true }
            return .success
        case .cancel: return .userCancelled
        case .pending: return .pending
        case .fail, .noprice: throw StoreKitError.networkError(URLError(.notConnectedToInternet))
        }
    }

    func hasEntitlement() async -> Bool { lock.withLock { entitled } }

    func sync() async throws {
        if mode == .fail { throw StoreKitError.networkError(URLError(.notConnectedToInternet)) }
    }

    func listen(onUpdate: @escaping @Sendable () async -> Void) -> Task<Void, Never>? { nil }
}
#endif

/// StoreKit 2: один non-consumable «Pro Lifetime» (D7). Цена — только `Product.displayPrice`, в коде её нет.
///
/// - при запуске — `Transaction.currentEntitlements` (проверенная транзакция без `revocationDate` → Pro);
/// - всё время работы — слушатель `Transaction.updates` (покупка на другом устройстве, Ask to Buy, возврат денег,
///   отзыв): после каждого обновления права пересчитываются, `ProAccess.isEntitled` меняется без перезапуска;
/// - Restore — `AppStore.sync()` (аккаунта приложения нет, D8).
///
/// Магазин — `StoreBackend`: в Release всегда StoreKit; в Debug подделка по `-AQUA_FAKE_STORE` и в хосте юнит-тестов.
/// Для разработки — `App/StoreKit/Products.storekit` в схеме (Run) и `SKTestSession` в юнит-тестах.
@MainActor
@Observable
final class PurchaseStore {
    nonisolated static let lifetimeID = "com.alfapine.divecolorcorrector.pro.lifetime"
    static let shared = PurchaseStore(pro: .shared, backend: defaultBackend())
    nonisolated static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "store")

    enum ProductState: Equatable {
        case loading
        case loaded(displayPrice: String)
        /// Не загрузился (нет сети, продукта нет в витрине) — карточка с Retry.
        case unavailable
    }

    private(set) var productState: ProductState = .loading
    private(set) var isPurchasing = false
    private(set) var isRestoring = false

    @ObservationIgnored let pro: ProAccess
    @ObservationIgnored let backend: any StoreBackend
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    init(pro: ProAccess, backend: any StoreBackend = AppStoreBackend()) {
        self.pro = pro
        self.backend = backend
    }

    static func defaultBackend() -> any StoreBackend {
        #if DEBUG
        if let mode = FakeStoreBackend.requestedMode() {
            log.info("fake store: \(mode.rawValue, privacy: .public)")
            return FakeStoreBackend(mode: mode)
        }
        if FakeStoreBackend.isUnitTestHost {
            // Хост юнит-тестов: тесты покупок поднимают свой `PurchaseStore` с `SKTestSession`.
            return FakeStoreBackend(mode: .cancel)
        }
        #endif
        return AppStoreBackend()
    }

    /// Запуск приложения: слушатель обновлений, текущие права, продукт.
    func start() {
        guard !started else { return }
        started = true
        updatesTask = backend.listen(onUpdate: Self.updateHandler(WeakRef(self)))
        Task {
            await refreshEntitlements()
            await loadProduct()
        }
    }

    func stop() {
        updatesTask?.cancel()
        updatesTask = nil
        started = false
    }

    /// Обработчик обновлений создаётся вне `@MainActor`, на главный поток — через `Task { @MainActor }`
    /// (иначе замыкание наследует изоляцию и падает на чужой очереди).
    private nonisolated static func updateHandler(_ ref: WeakRef<PurchaseStore>) -> @Sendable () async -> Void {
        {
            await Task { @MainActor in
                await ref.value?.refreshEntitlements()
            }.value
        }
    }

    // MARK: Продукт

    var displayPrice: String? {
        if case .loaded(let price) = productState { return price }
        return nil
    }

    func loadProduct() async {
        if case .loaded = productState { return }
        productState = .loading
        do {
            if let price = try await backend.loadDisplayPrice() {
                productState = .loaded(displayPrice: price)
            } else {
                Self.log.error("product \(Self.lifetimeID, privacy: .public) not found")
                productState = .unavailable
            }
        } catch {
            Self.log.error("products failed: \(error.localizedDescription, privacy: .public)")
            productState = .unavailable
        }
    }

    // MARK: Права

    /// Права по `Transaction.currentEntitlements`: проверенная транзакция Lifetime без `revocationDate` → Pro.
    func refreshEntitlements() async {
        let entitled = await backend.hasEntitlement()
        if pro.isEntitled != entitled {
            Self.log.info("entitlement changed: \(entitled ? "Pro" : "Free", privacy: .public)")
            pro.isEntitled = entitled
        }
    }

    nonisolated static func grantsPro(_ transaction: Transaction) -> Bool {
        grantsPro(productID: transaction.productID, revocationDate: transaction.revocationDate)
    }

    nonisolated static func grantsPro(productID: String, revocationDate: Date?) -> Bool {
        productID == lifetimeID && revocationDate == nil
    }

    // MARK: Покупка и Restore

    func purchase() async -> PurchaseOutcome {
        guard !isPurchasing else { return .cancelled }
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            return await handle(try await backend.purchase())
        } catch {
            Self.log.error("purchase failed: \(error.localizedDescription, privacy: .public)")
            return Self.isCancellation(error) ? .cancelled : .failed(Self.message(for: error))
        }
    }

    /// Ответ магазина → итог для S17.
    func handle(_ result: StorePurchaseResult) async -> PurchaseOutcome {
        switch result {
        case .success:
            await refreshEntitlements()
            return pro.isPro ? .purchased : .failed(Self.message(for: nil))
        case .unverified:
            return .failed(String(localized: "store.error.unverified"))
        case .userCancelled:
            return .cancelled
        case .pending:
            return .pending
        }
    }

    func restore() async -> RestoreOutcome {
        guard !isRestoring else { return .cancelled }
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await backend.sync()
        } catch {
            Self.log.error("restore failed: \(error.localizedDescription, privacy: .public)")
            if Self.isCancellation(error) { return .cancelled }
            // Синхронизация не удалась, но права могли прийти и без неё.
            await refreshEntitlements()
            return pro.isEntitled ? .restored : .failed(Self.message(for: error))
        }
        await refreshEntitlements()
        return pro.isEntitled ? .restored : .nothingToRestore
    }

    // MARK: Тексты ошибок

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if case StoreKitError.userCancelled = error { return true }
        if let error = error as? SKError, error.code == .paymentCancelled { return true }
        return error is CancellationError
    }

    /// Человеческий текст: нет сети — отдельно, остальное — «не получилось, попробуйте ещё раз».
    nonisolated static func message(for error: Error?) -> String {
        switch error {
        case StoreKitError.networkError?:
            return String(localized: "store.error.network")
        case let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost:
            return String(localized: "store.error.network")
        case StoreKitError.notAvailableInStorefront?, Product.PurchaseError.productUnavailable?:
            return String(localized: "store.error.unavailable")
        case Product.PurchaseError.purchaseNotAllowed?:
            return String(localized: "store.error.notAllowed")
        default:
            return String(localized: "store.error.generic")
        }
    }
}
