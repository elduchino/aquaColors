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
        // Этап 6: без онбординга S02 и мягкого paywall S04.
        app.launchArguments += ["-AQUA_SKIP_ONBOARDING", "1", "-AQUA_FAKE_STORE", "1", "-AQUA_RESET_SETTINGS", "1", "-AQUA_RESET_PRESETS", "1", "-AQUA_NO_REVEAL", "1"]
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

    /// Первое фото, целиком видимое на экране; если сверху только видео — сетка прокручивается.
    @MainActor
    private func firstPhotoCell(_ app: XCUIApplication) -> XCUIElement? {
        for _ in 0..<6 {
            let photos = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.cell.' AND label BEGINSWITH 'Photo'"))
            if let cell = photos.allElementsBoundByIndex.first(where: { $0.isHittable }) { return cell }
            app.descendants(matching: .any)["gallery.grid.scroll"].swipeUp()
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

    // MARK: Видео S09

    @MainActor
    private func firstVideoCell(_ app: XCUIApplication, skipping skip: Int = 0) -> XCUIElement? {
        // Только ячейки, видимые на экране (не тапать за краем), по порядку сетки.
        let videos = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.cell.' AND label BEGINSWITH 'Video'"))
            .allElementsBoundByIndex
            .filter { $0.isHittable }
            .sorted { Int($0.identifier.dropFirst("gallery.cell.".count)) ?? 0 < Int($1.identifier.dropFirst("gallery.cell.".count)) ?? 0 }
        return skip < videos.count ? videos[skip] : nil
    }

    /// Открыть ролик и дождаться ленты (конец анализа или Magic Wand из кэша).
    @MainActor
    private func openVideo(_ cell: XCUIElement, in app: XCUIApplication) {
        cell.tap()
        let resume = app.buttons["Continue editing"]
        let slider = app.sliders["editor.slider"]
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !slider.exists {
            if resume.exists { resume.tap() }
            _ = slider.waitForExistence(timeout: 1)
        }
    }

    /// Галерея → видео → S09 → конец анализа → Play → Split → назад → Discard → галерея.
    @MainActor
    func testVideoEditorPlaySplitAndBack() throws {
        let app = try launchToGallery()
        guard let cell = firstVideoCell(app) else {
            throw XCTSkip("Нет видео среди первых файлов (swift tools/sim-videos.swift build/sim-videos 1 && xcrun simctl addmedia booted build/sim-videos/*.mp4)")
        }
        cell.tap()
        // Сессия этого ролика уже есть — начать заново (анализ или Magic Wand из кэша).
        let startOver = app.buttons["Start over"]
        if startOver.waitForExistence(timeout: 3) { startOver.tap() }

        // Во время анализа уже есть панель видео: оригинал можно смотреть.
        let play = app.buttons["video.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 30), "Нет панели видео")
        XCTAssertTrue(app.descendants(matching: .any)["video.timeline"].exists)
        XCTAssertTrue(app.buttons["video.mute"].exists)

        let slider = app.sliders["editor.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 120), "Анализ не завершился")
        XCTAssertEqual(app.buttons["tool.magicWand"].value as? String, "On")

        // Play → Pause.
        XCTAssertEqual(play.label, "Play")
        play.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 3), "Не заиграло")

        // Split во время игры, затем оригинал (Revert-панель) и обратно.
        let compare = app.buttons["editor.compare"]
        compare.tap()
        XCTAssertTrue(app.descendants(matching: .any)["editor.splitLine"].waitForExistence(timeout: 3))
        compare.tap()
        XCTAssertTrue(app.buttons["editor.revert"].waitForExistence(timeout: 3))
        XCTAssertTrue(play.exists, "Панель видео пропала в режиме «Оригинал»")
        app.buttons["editor.pencil"].tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 3))

        // Время: длительность ↔ остаток.
        let trailing = app.buttons["video.trailingTime"]
        XCTAssertEqual(trailing.label, "Duration")
        trailing.tap()
        XCTAssertTrue(trailing.label == "Remaining time")

        // Правка (видимый инструмент) → назад → Discard → галерея.
        app.buttons["tool.saturation"].tap()
        slider.adjust(toNormalizedSliderPosition: 0.7)
        app.buttons["editor.back"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3), "Нет вопроса Save / Discard")
        discard.tap()
        XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5), "Не вернулись в галерею")
    }

    /// Замер памяти (вручную): 2 круга × 10 роликов открыть → Play 2 с → назад. Отметки `footprint` — в журнале
    /// (`log show --predicate 'subsystem == "com.alfapine.divecolorcorrector"'`). Запуск:
    /// `TEST_RUNNER_AQUA_MEMORY_TEST=1 xcodebuild … test -only-testing:DiveColorCorrectorUITests/SmokeUITests/testVideoOpenCloseMemory`.
    @MainActor
    func testVideoOpenCloseMemory() throws {
        guard ProcessInfo.processInfo.environment["AQUA_MEMORY_TEST"] != nil else {
            throw XCTSkip("Замер памяти — только по TEST_RUNNER_AQUA_MEMORY_TEST=1")
        }
        let app = try launchToGallery()
        for round in 0..<2 {
            for index in 0..<10 {
                guard let cell = firstVideoCell(app, skipping: index) else {
                    throw XCTSkip("Нужно 10 видимых роликов в начале галереи, найдено \(index)")
                }
                openVideo(cell, in: app)
                XCTAssertTrue(app.sliders["editor.slider"].exists, "круг \(round), ролик \(index): анализ не завершился")
                app.buttons["video.playPause"].tap()
                Thread.sleep(forTimeInterval: 2)
                app.buttons["editor.back"].tap()
                if app.buttons["Discard"].waitForExistence(timeout: 1) { app.buttons["Discard"].tap() }
                XCTAssertTrue(app.buttons["gallery.grid"].waitForExistence(timeout: 5))
                Thread.sleep(forTimeInterval: 1.5)
            }
        }
    }
}

