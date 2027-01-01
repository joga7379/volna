import XCTest
@testable import AboMusic

final class DismissTests: XCTestCase {
    private func swipe(_ x: CGFloat, _ y: CGFloat, dx: CGFloat = 0, dy: CGFloat = 200) -> Bool {
        NowPlayingView.isDismiss(start: CGPoint(x: x, y: y), move: CGSize(width: dx, height: dy), width: 1000)
    }

    func testSystemEdgeSwipesAreIgnored() {
        XCTAssertFalse(swipe(950, 2), "Пункт управления")
        XCTAssertFalse(swipe(100, 10), "уведомления")
    }

    func testPlayerStillCloses() {
        XCTAssertTrue(swipe(500, 15), "за полоску")
        XCTAssertTrue(swipe(300, 300), "за обложку")
        XCTAssertFalse(swipe(300, 300, dx: 300), "вбок — это ползунок")
        XCTAssertFalse(swipe(300, 300, dy: -200))
    }
}
