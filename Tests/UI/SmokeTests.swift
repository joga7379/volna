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
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("23-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.buttons["Ещё"].firstMatch.tap()
        sleep(1)
        shot("23a-menu")
        app.buttons["Эквалайзер"].firstMatch.tap()
        sleep(3)
        shot("23b-eq")
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "tree"; tree.lifetime = .keepAlways
        add(tree)
        app.buttons["Бас"].firstMatch.tap()
        sleep(1)
        shot("24-eq")
        app.buttons["Ровно"].firstMatch.tap()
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
}
