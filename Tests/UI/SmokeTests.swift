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
}
