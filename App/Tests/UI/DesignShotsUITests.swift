import XCTest

/// Этап 6.5: обход экранов со скриншотами для сравнения «до / после» дизайна. Не проверка, а съёмка:
/// запускается только с `TEST_RUNNER_AQUA_SHOTS_DIR=<папка>` (иначе пропускается), PNG пишутся в эту папку
/// (симулятор видит файловую систему Mac). Тема — системная (`xcrun simctl ui booted appearance dark|light`),
/// крупный шрифт — `TEST_RUNNER_AQUA_SHOTS_TEXT=accessibility2` и т. п.
final class DesignShotsUITests: XCTestCase {
    private var dir: URL!
    private var prefix = ""

    override func setUpWithError() throws {
        continueAfterFailure = true
        executionTimeAllowance = 600
        guard let path = ProcessInfo.processInfo.environment["AQUA_SHOTS_DIR"], !path.isEmpty else {
            throw XCTSkip("Съёмка экранов — только с TEST_RUNNER_AQUA_SHOTS_DIR")
        }
        dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        prefix = ProcessInfo.processInfo.environment["AQUA_SHOTS_PREFIX"] ?? ""
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments + ["-AQUA_FAKE_STORE", "1", "-AQUA_RESET_SETTINGS", "1", "-AQUA_RESET_PRESETS", "1", "-AQUA_NO_REVEAL", "1"]
        if let size = ProcessInfo.processInfo.environment["AQUA_SHOTS_TEXT"], !size.isEmpty {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size.prefix(1).uppercased() + size.dropFirst())"]
        }
        app.launch()
        return app
    }

    @MainActor
    private func shot(_ name: String, wait: Double = 0.8) {
        Thread.sleep(forTimeInterval: wait)
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: dir.appendingPathComponent("\(prefix)\(name).png"))
    }

    @MainActor
    private func tapIfExists(_ element: XCUIElement, timeout: Double = 2) {
        let element = element.firstMatch
        if element.waitForExistence(timeout: timeout) { element.tap() }
    }

    @MainActor
    private func toGallery(_ app: XCUIApplication) {
        tapIfExists(app.buttons["batch.recover.discard"], timeout: 2)
        _ = app.buttons["header.help"].waitForExistence(timeout: 10)
    }

    @MainActor
    private func back(_ app: XCUIApplication) {
        app.buttons["editor.back"].tap()
        tapIfExists(app.buttons["Discard"])
        _ = app.buttons["header.help"].waitForExistence(timeout: 5)
    }

    /// Первый запуск: S02 × 3 → (S03) → S04 → галерея S06, выбор, меню S15.
    @MainActor
    func test1FirstLaunchAndGallery() {
        let app = launch(["-AQUA_RESET_ONBOARDING", "1"])
        guard app.buttons["onboarding.continue"].waitForExistence(timeout: 10) else { return }
        shot("s02-1", wait: 5)
        app.buttons["onboarding.continue"].tap(); shot("s02-2")
        app.buttons["onboarding.continue"].tap(); shot("s02-3")
        app.buttons["onboarding.continue"].tap()
        if app.buttons["access.allow"].waitForExistence(timeout: 2) {
            shot("s03")
            app.buttons["access.allow"].tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Full Access' OR label CONTAINS[c] 'Allow'")).firstMatch
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        if app.buttons["paywall.close"].waitForExistence(timeout: 5) {
            shot("s04", wait: 2)
            app.buttons["paywall.close"].tap()
        }
        toGallery(app)
        shot("s06", wait: 2)
        let cells = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.cell.' AND label BEGINSWITH 'Photo'"))
            .allElementsBoundByIndex.filter(\.isHittable)
        if cells.count >= 3 {
            cells[0].press(forDuration: 0.8)
            cells[1].tap()
            cells[2].tap()
            shot("s06-select")
            if app.buttons["gallery.correct"].exists {
                app.buttons["gallery.correct"].tap()
                if app.buttons["batch.start"].waitForExistence(timeout: 3) {
                    shot("s12-choice")
                    app.buttons["batch.start"].tap()
                    if app.descendants(matching: .any)["batch.counter"].waitForExistence(timeout: 5) { shot("s12", wait: 0.3) }
                    if app.buttons["export.save"].waitForExistence(timeout: 120) {
                        shot("s13-batch")
                        app.buttons["export.save"].tap()
                        if app.buttons["export.done.done"].waitForExistence(timeout: 120) {
                            shot("s14-batch")
                            app.buttons["export.done.done"].tap()
                            shot("s12-done")
                        }
                    }
                }
            }
        }
        app.terminate()
        let again = launch([])
        toGallery(again)
        again.buttons["header.help"].tap()
        shot("s15")
    }

    /// Редактор фото на примере: S08, split S10, оригинал, пресеты S11, экспорт S13 → S14, S18, S16.
    @MainActor
    func test2PhotoEditor() {
        let app = launch(["-AQUA_SKIP_ONBOARDING", "1"])
        toGallery(app)
        app.buttons["header.help"].tap()
        tapIfExists(app.buttons["menu.examplePhoto"], timeout: 3)
        guard app.sliders["editor.slider"].waitForExistence(timeout: 90) else { return }
        shot("s08", wait: 1.5)
        app.buttons["editor.compare"].tap(); shot("s10-split", wait: 1.2)
        app.buttons["editor.compare"].tap(); shot("s10-original", wait: 1.2)
        tapIfExists(app.buttons["editor.pencil"])
        // Инструмент со знаком: Hue.
        let hue = app.buttons["tool.hue"]
        if hue.waitForExistence(timeout: 2) { hue.tap(); shot("s08-hue") }
        app.buttons["tool.colorCorrection"].tap()

        app.buttons["editor.presets"].tap()
        if app.buttons["preset.add"].waitForExistence(timeout: 3) {
            shot("s11", wait: 2)
            app.buttons["preset.cancel"].tap()
        }
        app.buttons["header.export"].tap()
        if app.buttons["export.save"].waitForExistence(timeout: 5) {
            shot("s13", wait: 2)
            app.swipeUp()
            shot("s13-bottom")
            app.buttons["export.save"].tap()
            if app.buttons["export.done.done"].waitForExistence(timeout: 60) {
                shot("s14", wait: 1.5)
                app.buttons["export.done.done"].tap()
            }
        }
        app.buttons["header.help"].tap()
        if app.buttons["help.close"].waitForExistence(timeout: 3) {
            shot("s18")
            app.buttons["help.close"].tap()
        }
        app.buttons["header.settings"].tap()
        if app.buttons["settings.close"].waitForExistence(timeout: 3) {
            shot("s16")
            app.swipeUp(); shot("s16-bottom")
            app.buttons["settings.close"].tap()
        }
        back(app)
    }

    /// Редактор видео на примере: S09 и paywall S17 от экспорта видео.
    @MainActor
    func test3VideoEditorAndPaywall() {
        let app = launch(["-AQUA_SKIP_ONBOARDING", "1"])
        toGallery(app)
        app.buttons["header.help"].tap()
        tapIfExists(app.buttons["menu.exampleVideo"], timeout: 3)
        guard app.sliders["editor.slider"].waitForExistence(timeout: 90) else { return }
        shot("s09", wait: 1.5)
        app.buttons["header.export"].tap()
        if app.buttons["paywall.close"].waitForExistence(timeout: 5) {
            shot("s17", wait: 2)
            app.buttons["paywall.close"].tap()
        }
        back(app)
    }
}
