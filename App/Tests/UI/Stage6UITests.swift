import XCTest

/// Этап 6: первый запуск (S02 → S03 → S04 → галерея), меню S15 и пример, помощь S18 и настройки S16,
/// гейт экспорта видео у Free (S17) с покупкой и возвратом к экспорту.
///
/// Магазин — подделка `-AQUA_FAKE_STORE 1` (только Debug): у действия Test в схеме нет StoreKit-конфигурации
/// (XcodeGen), а `SKTestSession` из процесса UI-теста на приложение не действует — без подделки приложение
/// обращается к настоящему App Store, и симулятор показывает вход в Apple Account. Настоящий StoreKit
/// проверяют юнит-тесты `PurchaseStoreTests` с `SKTestSession`.
final class Stage6UITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        // Действует при `-test-timeouts-enabled YES`: зависший тест падает, а не висит.
        executionTimeAllowance = 300
    }

    @MainActor
    private func launch(_ arguments: [String] = ["-AQUA_SKIP_ONBOARDING", "1"], store: String = "1") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments + ["-AQUA_FAKE_STORE", store, "-AQUA_RESET_SETTINGS", "1", "-AQUA_RESET_PRESETS", "1", "-AQUA_NO_REVEAL", "1"]
        app.launch()
        return app
    }

    @MainActor
    private func allowPhotosIfAsked(_ app: XCUIApplication) {
        guard app.buttons["access.allow"].waitForExistence(timeout: 2) else { return }
        app.buttons["access.allow"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Full Access' OR label CONTAINS[c] 'Allow'")).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
    }

    @MainActor
    private func dismissBatchRecovery(_ app: XCUIApplication) {
        let discard = app.buttons["batch.recover.discard"]
        if discard.waitForExistence(timeout: 1) { discard.tap() }
    }

    @MainActor
    private func openExample(_ app: XCUIApplication, _ id: String) {
        dismissBatchRecovery(app)
        XCTAssertTrue(app.buttons["header.help"].waitForExistence(timeout: 10), "Нет шапки галереи")
        app.buttons["header.help"].tap()
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 3), "Меню S15 не открылось")
        app.buttons[id].tap()
        XCTAssertTrue(app.descendants(matching: .any)["example.banner"].waitForExistence(timeout: 10), "Нет плашки примера")
        XCTAssertTrue(app.sliders["editor.slider"].waitForExistence(timeout: 90), "Magic Wand примера не завершился")
    }

    @MainActor
    private func backToGallery(_ app: XCUIApplication) {
        app.buttons["editor.back"].tap()
        let discard = app.buttons["Discard"]
        if discard.waitForExistence(timeout: 2) { discard.tap() }
        XCTAssertTrue(app.buttons["header.help"].waitForExistence(timeout: 5), "Не вернулись в галерею")
    }

    /// S02 (Continue × 3) → S03, если доступ не запрошен → S04 (крестик) → галерея; второй запуск — сразу галерея.
    @MainActor
    func testFirstLaunchOnboardingSoftPaywallGallery() {
        var app = launch(["-AQUA_RESET_ONBOARDING", "1"])
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10), "Нет онбординга S02")
        XCTAssertTrue(app.buttons["onboarding.skip"].exists)
        for _ in 0..<3 { app.buttons["onboarding.continue"].tap() }
        allowPhotosIfAsked(app)
        XCTAssertTrue(app.buttons["paywall.close"].waitForExistence(timeout: 10), "Нет мягкого paywall S04")
        XCTAssertTrue(app.buttons["paywall.restore"].exists)
        app.buttons["paywall.close"].tap()
        dismissBatchRecovery(app)
        XCTAssertTrue(app.buttons["header.help"].waitForExistence(timeout: 10), "Нет галереи после S04")

        app.terminate()
        app = launch([])
        dismissBatchRecovery(app)
        XCTAssertTrue(app.buttons["header.help"].waitForExistence(timeout: 10), "Повторный запуск — не галерея")
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)
        XCTAssertFalse(app.buttons["paywall.close"].exists)
    }

    /// S15 → Example Photo (плашка, Magic Wand) → «?» в редакторе = S18 → шестерёнка = S16 → назад в галерею.
    @MainActor
    func testMenuExampleHelpAndSettings() {
        let app = launch()
        openExample(app, "menu.examplePhoto")

        app.buttons["header.help"].tap()
        XCTAssertTrue(app.buttons["help.close"].waitForExistence(timeout: 3), "S18 не открылась")
        XCTAssertTrue(app.buttons["help.showOnboarding"].exists)
        app.buttons["help.close"].tap()

        app.buttons["header.settings"].tap()
        XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 3), "S16 не открылась")
        let dark = app.buttons["settings.appearance.dark"]
        let system = app.buttons["settings.appearance.system"]
        XCTAssertTrue(dark.waitForExistence(timeout: 2))
        dark.tap()
        XCTAssertTrue(dark.isSelected, "Dark не выбран")
        system.tap()
        XCTAssertTrue(system.isSelected, "Follow System не выбран")
        app.buttons["settings.close"].tap()
        XCTAssertFalse(app.buttons["settings.close"].waitForExistence(timeout: 1))

        backToGallery(app)
    }

    /// Free: экспорт видео → S17 → покупка (подделка магазина) → «You are Pro» → Continue → открываются опции S13.
    @MainActor
    func testFreeVideoExportPaywallPurchaseContinuesExport() throws {
        let app = launch()
        openExample(app, "menu.exampleVideo")
        app.buttons["header.export"].tap()
        XCTAssertTrue(app.buttons["paywall.close"].waitForExistence(timeout: 5), "У Free экспорт видео без paywall")
        XCTAssertTrue(app.staticTexts["paywall.reason"].exists || app.descendants(matching: .any)["paywall.reason"].exists)

        // Карточка тарифа — один элемент VoiceOver: цена подделки магазина входит в его подпись.
        let plan = app.descendants(matching: .any)["paywall.plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "Нет карточки тарифа")
        let priced = expectation(for: NSPredicate(format: "label CONTAINS[c] 'fake store'"), evaluatedWith: plan)
        wait(for: [priced], timeout: 10)
        app.buttons["paywall.continue"].tap()
        XCTAssertTrue(app.buttons["paywall.success.continue"].waitForExistence(timeout: 15), "Нет «You are Pro»")
        app.buttons["paywall.success.continue"].tap()
        XCTAssertTrue(app.buttons["export.save"].waitForExistence(timeout: 10), "После покупки экспорт не продолжился")
        XCTAssertTrue(app.descendants(matching: .any)["export.videoQuality"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["export.removeWatermark"].exists, "У Pro предложено убрать знак")
    }

    /// Цена не загрузилась: Continue неактивна, пока Retry в карточке не вернёт цену.
    @MainActor
    func testPaywallWithoutPriceDisablesContinue() throws {
        let app = launch(store: "noprice")
        openExample(app, "menu.exampleVideo")
        app.buttons["header.export"].tap()
        XCTAssertTrue(app.buttons["paywall.close"].waitForExistence(timeout: 5), "У Free экспорт видео без paywall")
        let plan = app.descendants(matching: .any)["paywall.plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "Нет карточки тарифа")
        let unpriced = expectation(for: NSPredicate(format: "label CONTAINS[c] 'retry'"), evaluatedWith: plan)
        wait(for: [unpriced], timeout: 10)
        XCTAssertFalse(app.buttons["paywall.continue"].isEnabled, "Continue активна без цены")
        app.buttons["paywall.close"].tap()
    }
}
