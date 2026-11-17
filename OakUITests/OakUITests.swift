import XCTest

final class OakUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testPromptSubmitShowsAnswerAndMenuSections() throws {
        let app = XCUIApplication()
        app.launch()

        let field = app.textViews["promptField"].exists ? app.textViews["promptField"] : app.textFields["promptField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Find the weather in Tokyo")
        app.buttons["submitButton"].tap()

        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "submitting calls AgentSession.start and shows an answer")

        app.buttons["menuButton"].tap()
        XCTAssertTrue(app.buttons["menuSkills"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["menuSettings"].exists)
        XCTAssertTrue(app.buttons["Reload"].exists)
    }
}
