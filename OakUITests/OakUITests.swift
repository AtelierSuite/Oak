import XCTest

final class OakUITests: XCTestCase {
    @MainActor
    func testLaunchShowsMainScreen() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }
}
