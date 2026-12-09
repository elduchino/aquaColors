import XCTest

/// Смоук: запуск → галерея → фото → редактор с Magic Wand → назад (Discard) → галерея.
/// Перед запуском выдать доступ: `xcrun simctl privacy booted grant photos com.alfapine.divecolorcorrector`
/// и добавить в симулятор хотя бы одно фото (`xcrun simctl addmedia booted samples/*.JPG`).
final class SmokeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launchToGallery() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        // Если доступ не выдан заранее — S03 и системный диалог.
        if app.buttons["access.allow"].waitForExistence(timeout: 2) {
            app.buttons["access.allow"].tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Full Access' OR label CONTAINS[c] 'Allow'")).firstMatch
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        guard app.descendants(matching: .any)["gallery.cell.0"].waitForExistence(timeout: 10) else {
            throw XCTSkip("В библиотеке симулятора нет файлов или нет доступа к «Фото»")
        }
        return app
    }

    @MainActor
    private func firstPhotoCell(_ app: XCUIApplication) -> XCUIElement? {
        for index in 0..<30 {
            let cell = app.descendants(matching: .any)["gallery.cell.\(index)"]
            guard cell.exists else { break }
            if cell.label.hasPrefix("Photo") { return cell }
        }
        return nil
    }

    @MainActor
    func testGalleryEditorAndBack() throws {
        let app = try launchToGallery()
        XCTAssertTrue(app.buttons["gallery.grid"].exists)
        XCTAssertFalse(app.buttons["gallery.editSelected"].isEnabled)

        let cell = try XCTUnwrap(firstPhotoCell(app), "Нет фото среди первых файлов")
        cell.tap()

        // Если у файла уже была сессия — начать заново.
        let startOver = app.buttons["Start over"]
        if startOver.waitForExistence(timeout: 3) { startOver.tap() }

        let slider = app.sliders["editor.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 30), "Magic Wand не завершился")
        XCTAssertEqual(app.buttons["tool.magicWand"].value as? String, "On")
        let value = app.descendants(matching: .any)["editor.value"]
        XCTAssertTrue(value.exists)

        // Правка → назад → Save / Discard / Cancel → Discard.
        app.buttons["tool.hue"].tap()
        slider.adjust(toNormalizedSliderPosition: 0.6)
        app.buttons["editor.back"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3), "Нет вопроса Save / Discard")
        discard.tap()
        XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5), "Не вернулись в галерею")
    }

    @MainActor
    func testCompareCycleAndRevertBar() throws {
        let app = try launchToGallery()
        let cell = try XCTUnwrap(firstPhotoCell(app))
        cell.tap()
        let startOver = app.buttons["Start over"]
        if startOver.waitForExistence(timeout: 3) { startOver.tap() }
        XCTAssertTrue(app.sliders["editor.slider"].waitForExistence(timeout: 30))
        let compare = app.buttons["editor.compare"]
        compare.tap() // Split
        XCTAssertTrue(app.descendants(matching: .any)["editor.splitLine"].waitForExistence(timeout: 2))
        compare.tap() // Оригинал: лента скрыта, Revert и карандаш
        XCTAssertTrue(app.buttons["editor.revert"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.sliders["editor.slider"].exists)
        app.buttons["editor.pencil"].tap()
        XCTAssertTrue(app.sliders["editor.slider"].waitForExistence(timeout: 2))
        app.buttons["editor.back"].tap()
        if app.buttons["Discard"].waitForExistence(timeout: 2) { app.buttons["Discard"].tap() }
        XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLongPressSelectionAndCancel() throws {
        let app = try launchToGallery()
        let cell = app.descendants(matching: .any)["gallery.cell.0"]
        cell.press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["gallery.editSelected"].isEnabled)
        let second = app.descendants(matching: .any)["gallery.cell.1"]
        if second.exists {
            second.tap()
            XCTAssertTrue(app.buttons["gallery.correct"].waitForExistence(timeout: 2))
        }
        app.buttons["gallery.cancelSelection"].tap()
        XCTAssertFalse(app.buttons["gallery.editSelected"].isEnabled)
    }
}
