import XCTest

/// Проходим по всем экранам и снимаем их: падение любого экрана валит проверку.
final class SmokeTests: XCTestCase {
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testWalkThroughTabs() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        sleep(12)
        shot("01-home")
        for (i, tab) in ["Поиск", "Медиатека", "Ассистент"].enumerated() {
            let b = app.tabBars.buttons[tab].firstMatch
            if b.waitForExistence(timeout: 5) { b.tap() } else { app.buttons[tab].firstMatch.tap() }
            sleep(2)
            shot("0\(i + 2)-tab")
            XCTAssertEqual(app.state, .runningForeground)
        }
    }

    @MainActor
    func testLibraryStatsAndSettings() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Медиатека"].firstMatch.tap()
        let stats = app.staticTexts["Статистика"].firstMatch
        XCTAssertTrue(stats.waitForExistence(timeout: 10))
        stats.tap()
        sleep(2)
        shot("10-stats")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testPlayerTimerEqualizerAndSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let mini = app.staticTexts["Ночной рейс"].firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout: 15), "сохранённый трек должен стоять в мини-плеере")
        mini.tap()
        sleep(2)
        app.buttons["Играть"].firstMatch.tap()
        sleep(3)
        shot("20-player")
        app.buttons["Ещё"].firstMatch.tap()
        sleep(1)
        shot("21-menu")
        app.buttons["Таймер сна"].firstMatch.tap()
        sleep(1)
        app.buttons["15 минут"].firstMatch.tap()
        sleep(2)
        shot("22-timer")
        app.buttons["Ещё"].firstMatch.tap()
        sleep(1)
        shot("23a-menu")
        app.buttons["Эквалайзер"].firstMatch.tap()
        sleep(3)
        shot("23b-eq")
        app.buttons["Бас"].firstMatch.tap()
        sleep(1)
        shot("24-eq")
        app.buttons["Ровно"].firstMatch.tap()
        app.buttons["Готово"].firstMatch.tap()
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("23-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground)

        app.terminate()
        app.launch()
        app.buttons["Настройки"].firstMatch.tap()
        sleep(2)
        shot("25-settings")
        app.swipeUp()
        sleep(1)
        shot("26-settings2")
        app.terminate()
        app.launch()
        app.buttons["Медиатека"].firstMatch.tap()
        app.staticTexts["Статистика"].firstMatch.tap()
        sleep(3)
        shot("27-stats")
    }

    /// Пункт управления поверх плеера обрывает свайп: плеер обязан вернуться на место.
    @MainActor
    func testControlCenterDoesNotShiftPlayer() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let mini = app.staticTexts["Ночной рейс"].firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout: 15))
        mini.tap()
        sleep(2)
        let more = app.buttons["Ещё"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        let before = more.frame
        XCTAssertGreaterThanOrEqual(app.descendants(matching: .any)["Свернуть плеер"].firstMatch.frame.midY, 8, "полоска должна быть на экране")
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.0))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
        sleep(2)
        shot("30-control-center")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        sleep(2)
        shot("31-after")
        if more.exists { XCTAssertEqual(more.frame.minY, before.minY, accuracy: 1, "плеер съехал") }
    }
}
