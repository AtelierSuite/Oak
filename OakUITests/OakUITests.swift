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

final class ControlLockUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// #6: while `.agent`, taps on the page don't reach it but the agent's click does; in
    /// `.handoff` the user can tap and the agent's click tool is rejected.
    @MainActor
    func testUserInputIsBlockedWhileAgentHasControl() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OakHarness", "lock"]
        app.launch()

        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["phase: agent"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.otherElements["agentPill"].exists || app.buttons["overlayStop"].exists)

        // The user taps the page button while the agent has control: nothing happens.
        let button = web.buttons["Count 0"]
        XCTAssertTrue(button.exists)
        for _ in 0..<3 { button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(web.buttons["Count 0"].exists, "user taps are blocked while locked")

        // The agent's InputDriver.click goes through.
        XCTAssertTrue(web.buttons["Count 1"].waitForExistence(timeout: 10), "agent click works while locked")

        // Handoff: the agent's click tool is rejected, the user can tap.
        let handoffStatus = web.staticTexts.containing(NSPredicate(format: "label CONTAINS 'user has control'")).firstMatch
        XCTAssertTrue(handoffStatus.waitForExistence(timeout: 10))
        XCTAssertTrue(app.otherElements["handoffBanner"].exists || app.buttons["handoffDone"].exists)
        web.buttons["Count 1"].tap()
        XCTAssertTrue(web.buttons["Count 2"].waitForExistence(timeout: 5), "user can click during a handoff")
    }
}
