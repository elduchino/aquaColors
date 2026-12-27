import Foundation
import StoreKit
import StoreKitTest
import Testing
@testable import DiveColorCorrector

/// StoreKit 2 в тестовом окружении (`SKTestSession` + `App/StoreKit/Products.storekit` в ресурсах тестов):
/// покупка → Pro, отмена, Ask to Buy, Restore, возврат денег → Free. Сессия общая для процесса — тесты по очереди.
/// Настоящий `AppStore.sync()` не вызывается (заглушка `syncAction`): даже в тестовой сессии он может показать
/// системный вход в Apple Account и повесить прогон. Предел времени — чтобы зависание падало тестом.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PurchaseStoreTests {
    static func session() throws -> SKTestSession {
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.askToBuyEnabled = false
        session.clearTransactions()
        return session
    }

    static func store() -> (PurchaseStore, ProAccess) {
        let pro = ProAccess(isPro: nil, settings: nil)
        let backend = AppStoreBackend(syncAction: {})
        return (PurchaseStore(pro: pro, backend: backend), pro)
    }

    /// `Transaction.currentEntitlements` после изменения в тестовой сессии обновляется не мгновенно.
    static func waitEntitlement(_ store: PurchaseStore, equals value: Bool) async -> Bool {
        for _ in 0..<20 {
            await store.refreshEntitlements()
            if store.pro.isEntitled == value { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    @Test func productLoadsWithDisplayPrice() async throws {
        _ = try Self.session()
        let (store, _) = Self.store()
        await store.loadProduct()
        let price = try #require(store.displayPrice)
        #expect(!price.isEmpty)
    }

    @Test func purchaseGrantsProAndRefundRevokes() async throws {
        let session = try Self.session()
        let (store, pro) = Self.store()
        guard !ProAccess.debugOverride() else { return }
        await store.loadProduct()
        #expect(await store.purchase() == .purchased)
        #expect(pro.isPro)

        let transaction = try #require(session.allTransactions().first { $0.productIdentifier == PurchaseStore.lifetimeID })
        try session.refundTransaction(identifier: transaction.identifier)
        #expect(await Self.waitEntitlement(store, equals: false))
        #expect(!pro.isPro)
    }

    @Test func askToBuyIsPending() async throws {
        let session = try Self.session()
        session.askToBuyEnabled = true
        let (store, pro) = Self.store()
        guard !ProAccess.debugOverride() else { return }
        await store.loadProduct()
        #expect(await store.purchase() == .pending)
        #expect(!pro.isPro)
    }

    @Test func restoreFindsEarlierPurchase() async throws {
        let session = try Self.session()
        // Покупка «на другом устройстве»: транзакция есть, приложение о ней не знает.
        try await session.buyProduct(identifier: PurchaseStore.lifetimeID)
        let (store, pro) = Self.store()
        #expect(!pro.isEntitled)
        #expect(await store.restore() == .restored)
        #expect(pro.isPro)
    }

    @Test func nothingToRestoreWithoutPurchases() async throws {
        _ = try Self.session()
        let (store, pro) = Self.store()
        guard !ProAccess.debugOverride() else { return }
        let outcome = await store.restore()
        #expect(outcome == .nothingToRestore || { if case .failed = outcome { true } else { false } }())
        #expect(!pro.isPro)
    }

    @Test func cancelledAndPendingResults() async {
        _ = try? Self.session()
        let (store, pro) = Self.store()
        #expect(await store.handle(.userCancelled) == .cancelled)
        #expect(await store.handle(.pending) == .pending)
        #expect(pro.isEntitled == false)
    }

    @Test func revokedTransactionDoesNotGrantPro() {
        #expect(PurchaseStore.grantsPro(productID: PurchaseStore.lifetimeID, revocationDate: nil))
        #expect(!PurchaseStore.grantsPro(productID: PurchaseStore.lifetimeID, revocationDate: .now))
        #expect(!PurchaseStore.grantsPro(productID: "other", revocationDate: nil))
    }

    /// Подделка магазина (UI-тесты, `-AQUA_FAKE_STORE`): покупка → Pro, Restore находит её; отмена и pending.
    @Test func fakeStoreModes() async {
        let pro = ProAccess(isPro: nil, settings: nil)
        guard !ProAccess.debugOverride() else { return }
        let store = PurchaseStore(pro: pro, backend: FakeStoreBackend(mode: .purchase))
        await store.loadProduct()
        #expect(store.displayPrice != nil)
        #expect(await store.purchase() == .purchased)
        #expect(pro.isPro)
        #expect(await store.restore() == .restored)

        let cancel = PurchaseStore(pro: ProAccess(isPro: nil, settings: nil), backend: FakeStoreBackend(mode: .cancel))
        #expect(await cancel.purchase() == .cancelled)
        #expect(await cancel.restore() == .nothingToRestore)
        let pending = PurchaseStore(pro: ProAccess(isPro: nil, settings: nil), backend: FakeStoreBackend(mode: .pending))
        #expect(await pending.purchase() == .pending)
        let noPrice = PurchaseStore(pro: ProAccess(isPro: nil, settings: nil), backend: FakeStoreBackend(mode: .noprice))
        await noPrice.loadProduct()
        #expect(noPrice.productState == .unavailable)
        #expect(FakeStoreBackend.requestedMode(environment: ["AQUA_FAKE_STORE": "pending"], defaults: UserDefaults(suiteName: "fake-store-test")!) == .pending)
        #expect(FakeStoreBackend.requestedMode(environment: [:], defaults: UserDefaults(suiteName: "fake-store-test")!) == nil)
    }

    /// Хост юнит-тестов не обращается к настоящему App Store.
    @Test func unitTestHostUsesFakeStore() {
        #expect(PurchaseStore.shared.backend is FakeStoreBackend)
    }

    @Test func errorMessagesAreHuman() {
        #expect(PurchaseStore.message(for: StoreKitError.networkError(URLError(.notConnectedToInternet)))
            == String(localized: "store.error.network"))
        #expect(PurchaseStore.message(for: nil) == String(localized: "store.error.generic"))
        #expect(PurchaseStore.isCancellation(StoreKitError.userCancelled))
        #expect(!PurchaseStore.isCancellation(StoreKitError.unknown))
    }
}
