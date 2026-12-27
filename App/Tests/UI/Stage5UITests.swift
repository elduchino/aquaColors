import XCTest

/// Этап 5: экспорт фото (S13 → S14), пачка из 3 фото (S12 → S13 → S14), пресеты (Add → Delete).
/// Нужны доступ к «Фото» и хотя бы 3 фото в медиатеке симулятора (см. `SmokeUITests`).
final class Stage5UITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launchToGallery() throws -> XCUIApplication {
        let app = XCUIApplication()
        // Этап 6: без онбординга S02 и мягкого paywall S04.
        app.launchArguments += ["-AQUA_SKIP_ONBOARDING", "1", "-AQUA_FAKE_STORE", "1", "-AQUA_RESET_SETTINGS", "1", "-AQUA_RESET_PRESETS", "1", "-AQUA_NO_REVEAL", "1"]
        app.launch()
        if app.buttons["access.allow"].waitForExistence(timeout: 2) {
            app.buttons["access.allow"].tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Full Access' OR label CONTAINS[c] 'Allow'")).firstMatch
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        // Незавершённая пачка прошлого запуска — забыть.
        let discard = app.buttons["batch.recover.discard"]
        if discard.waitForExistence(timeout: 2) { discard.tap() }
        guard app.descendants(matching: .any)["gallery.cell.0"].waitForExistence(timeout: 10) else {
            throw XCTSkip("В библиотеке симулятора нет файлов или нет доступа к «Фото»")
        }
        return app
    }

    /// Видимые (не за краем экрана) ячейки фото по порядку сетки; при нехватке сетка прокручивается.
    @MainActor
    private func visiblePhotoCells(_ app: XCUIApplication, count: Int) -> [XCUIElement] {
        for _ in 0..<6 {
            let cells = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.cell.' AND label BEGINSWITH 'Photo'"))
                .allElementsBoundByIndex
                .filter { $0.isHittable }
                .sorted { Int($0.identifier.dropFirst("gallery.cell.".count)) ?? 0 < Int($1.identifier.dropFirst("gallery.cell.".count)) ?? 0 }
            if cells.count >= count { return Array(cells.prefix(count)) }
            app.descendants(matching: .any)["gallery.grid.scroll"].swipeUp()
        }
        return []
    }

    @MainActor
    private func openFirstPhoto(_ app: XCUIApplication) throws {
        let cell = try XCTUnwrap(visiblePhotoCells(app, count: 1).first, "Нет фото среди первых файлов")
        cell.tap()
        let startOver = app.buttons["Start over"]
        if startOver.waitForExistence(timeout: 3) { startOver.tap() }
        XCTAssertTrue(app.sliders["editor.slider"].waitForExistence(timeout: 60), "Magic Wand не завершился")
    }

    @MainActor
    private func backToGallery(_ app: XCUIApplication) {
        app.buttons["editor.back"].tap()
        let discard = app.buttons["Discard"]
        if discard.waitForExistence(timeout: 2) { discard.tap() }
        XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5), "Не вернулись в галерею")
    }

    /// Поток A: фото → экспорт → S13 Cancel → снова → Save → S14 → Done → галерея.
    @MainActor
    func testPhotoExportSaveAndDone() throws {
        let app = try launchToGallery()
        try openFirstPhoto(app)

        let export = app.buttons["header.export"]
        XCTAssertTrue(export.isEnabled)
        export.tap()
        let save = app.buttons["export.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Нет S13")
        XCTAssertTrue(app.descendants(matching: .any)["export.size"].exists)
        app.buttons["export.cancel"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 3), "S13 не закрылся по Cancel")

        export.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let done = app.buttons["export.done.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 60), "Нет S14")
        XCTAssertTrue(app.descendants(matching: .any)["export.done.title"].exists)
        XCTAssertTrue(app.buttons["export.done.share"].exists)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
        backToGallery(app)
    }

    /// Поток B: 3 фото → Correct → Auto → очередь → S13 → Save → S14 со сводкой → Done → галерея.
    @MainActor
    func testBatchOfThreePhotos() throws {
        let app = try launchToGallery()
        let cells = visiblePhotoCells(app, count: 3)
        guard cells.count == 3 else { throw XCTSkip("Нужно 3 видимых фото") }
        cells[0].press(forDuration: 0.8)
        cells[1].tap()
        cells[2].tap()
        let correct = app.buttons["gallery.correct"]
        XCTAssertTrue(correct.waitForExistence(timeout: 2))
        correct.tap()

        let start = app.buttons["batch.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 3), "Нет выбора Auto / пресет")
        XCTAssertTrue(app.buttons["batch.choice.auto"].isSelected)
        start.tap()
        XCTAssertTrue(app.descendants(matching: .any)["batch.counter"].waitForExistence(timeout: 5), "Нет очереди S12")

        let save = app.buttons["export.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 120), "Анализ пачки не закончился")
        save.tap()
        let summary = app.descendants(matching: .any)["export.done.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 120), "Нет S14 пачки")
        XCTAssertTrue(summary.label.contains("3"), "Сводка: \(summary.label)")
        app.buttons["export.done.done"].tap()
        XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5), "Не вернулись в галерею")
    }

    /// Пресеты S11: Add (текущие значения) → в списке → Delete; Cancel закрывает лист.
    @MainActor
    func testPresetAddAndDelete() throws {
        let app = try launchToGallery()
        try openFirstPhoto(app)
        let name = "UI \(Int.random(in: 100...999))"

        app.buttons["editor.presets"].tap()
        let add = app.buttons["preset.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 3), "Нет листа S11")
        add.tap()
        let field = app.textFields["preset.name"]
        if !field.waitForExistence(timeout: 3) {
            throw XCTSkip("Лимит Free: 3 своих пресета уже есть")
        }
        field.tap()
        field.typeText(name)
        app.buttons["preset.add.save"].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 3), "Лист не закрылся после Save")

        app.buttons["editor.presets"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "Нового пресета нет в списке")
        row.press(forDuration: 1.0)
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "Нет контекстного меню")
        delete.tap()
        let confirm = app.buttons["preset.delete.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 3), "Пресет не удалён")
        app.buttons["preset.cancel"].tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 3), "S11 не закрылся по Cancel")
        backToGallery(app)
    }
}
