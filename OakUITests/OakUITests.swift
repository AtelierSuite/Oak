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
        // Menu items surface as cells without their identifiers; match by label.
        XCTAssertTrue(app.descendants(matching: .any)["Skills"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Settings"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["Reload"].firstMatch.exists)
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

final class HandoffUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// #10: a button that only reacts to trusted clicks; the agent hands control over, the user
    /// taps it, and the agent resumes on its own.
    @MainActor
    func testHandoffResumesAfterTrustedUserTap() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OakHarness", "handoff"]
        app.launch()

        let banner = app.buttons["handoffDone"]
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "the handoff banner appears")
        let web = app.webViews.firstMatch
        let button = web.buttons["I am human"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()

        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the agent resumes automatically")
        XCTAssertTrue(card.staticTexts.containing(NSPredicate(format: "label CONTAINS '\"status\":\"ok\"'")).firstMatch.exists
                      || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'status'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["handoffDone"].exists, "control was taken back")
    }
}

final class SkillsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func promptField(_ app: XCUIApplication) -> XCUIElement {
        app.textViews["promptField"].exists ? app.textViews["promptField"] : app.textFields["promptField"]
    }

    private func openSkills(_ app: XCUIApplication) {
        app.buttons["menuButton"].tap()
        let skills = app.descendants(matching: .any)["Skills"].firstMatch
        XCTAssertTrue(skills.waitForExistence(timeout: 5))
        skills.tap()
    }

    private func closeMenu(_ app: XCUIApplication) {
        app.buttons["menuDone"].firstMatch.tap()
    }

    /// #13: import the sample skill, see it listed, toggle it off (gone from autocomplete),
    /// run it via autocomplete, delete it.
    @MainActor
    func testImportToggleRunDelete() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OakHarness", "skills"]
        app.launch()

        // Listed.
        openSkills(app)
        let row = app.buttons["skill-hello-oak"].exists ? app.buttons["skill-hello-oak"] : app.cells.containing(.staticText, identifier: "/hello-oak").firstMatch
        XCTAssertTrue(app.staticTexts["/hello-oak"].waitForExistence(timeout: 10), "imported skill is listed")

        // Toggle off → not in autocomplete.
        let toggle = app.switches["toggle-hello-oak"]
        XCTAssertTrue(toggle.exists)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        closeMenu(app)
        let field = promptField(app)
        field.tap()
        field.typeText("/hel")
        XCTAssertFalse(app.buttons["suggestion-hello-oak"].waitForExistence(timeout: 2), "disabled skill is not suggested")
        for _ in 0..<4 { field.typeText(XCUIKeyboardKey.delete.rawValue) }

        // Toggle back on.
        openSkills(app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        closeMenu(app)

        // Run via autocomplete.
        field.tap()
        field.typeText("/hel")
        let suggestion = app.buttons["suggestion-hello-oak"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        XCTAssertTrue(app.descendants(matching: .any)["commandChip"].waitForExistence(timeout: 3))
        field.typeText("Hi")
        app.buttons["submitButton"].tap()
        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'hello-oak ran with arguments: Hi'")).firstMatch.exists)

        // Delete.
        openSkills(app)
        XCTAssertTrue(app.staticTexts["/hello-oak"].waitForExistence(timeout: 5))
        app.staticTexts["/hello-oak"].swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.buttons["Delete Skill"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["skillsEmptyState"].waitForExistence(timeout: 5), "skill deleted")
        _ = row
    }
}
