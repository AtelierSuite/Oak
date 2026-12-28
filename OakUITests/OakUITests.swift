import XCTest

@MainActor
private extension XCUIApplication {
    func editOmnibox() -> XCUIElement {
        let edit = buttons["adaptive.omnibox.edit"]
        if edit.exists { edit.tap() }
        let field = textViews["promptField"].exists ? textViews["promptField"] : textFields["promptField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        return field
    }
}

final class OakUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTypingCommandLeavesOnlyArgumentsInField() {
        let app = XCUIApplication()
        app.launch()
        let field = app.editOmnibox()
        field.typeText("/stop ")
        let chip = app.descendants(matching: .any)["commandChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 3))
        field.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello")
        XCTAssertEqual(chip.frame.midY, field.frame.midY, accuracy: 2)
    }

    @MainActor
    func testPromptSubmitShowsAnswerAndTabOverview() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()

        let field = app.editOmnibox()
        field.typeText("Find the weather in Tokyo")
        app.buttons["submitButton"].tap()

        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "submitting calls AgentSession.start and shows an answer")

        #if os(iOS)
        let tabs = app.buttons["tabsButton"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["backButton"].exists)
        tabs.tap()
        XCTAssertTrue(app.buttons["skillsButton"].waitForExistence(timeout: 5), "Skills is in the tab overview")
        XCTAssertTrue(app.buttons["settingsButton"].exists, "Settings is in the tab overview")
        #else
        XCTAssertTrue(app.buttons["reloadButton"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.otherElements["taskSidebar"].exists)
        XCTAssertTrue(app.menuItems["Skills…"].exists, "Skills is in the app menu")
        #endif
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
        XCTAssertTrue(app.otherElements["agentPill"].exists)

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
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '\"status\":\"ok\"'")).firstMatch.exists)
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
        #if os(iOS)
        let tabs = app.buttons["tabsButton"]
        // While the prompt is being edited it takes the whole bar; a tap on the page ends that.
        if !tabs.exists { app.webViews.firstMatch.tap() }
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        tabs.tap()
        let skills = app.buttons["skillsButton"]
        XCTAssertTrue(skills.waitForExistence(timeout: 5))
        skills.tap()
        #else
        app.menuBars.menuBarItems["Oak"].click()
        app.menuItems["Skills…"].click()
        #endif
    }

    private func closeMenu(_ app: XCUIApplication) {
        app.buttons["menuDone"].firstMatch.tap()
        #if os(iOS)
        // Back from the tab overview to the page.
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        _ = promptField(app).waitForExistence(timeout: 5)
        #endif
    }

    /// #13: import the sample skill, see it listed, toggle it off (gone from autocomplete),
    /// run it via autocomplete, delete it.
    @MainActor
    func testImportToggleRunDelete() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OakHarness", "skills", "-AppleLanguages", "(en)"]
        app.launch()

        openSkills(app)
        XCTAssertTrue(app.staticTexts["/hello-oak"].waitForExistence(timeout: 10), "imported skill is listed")

        let toggle = app.switches["toggle-hello-oak"]
        XCTAssertTrue(toggle.exists)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        closeMenu(app)
        let field = promptField(app)
        field.tap()
        field.typeText("/hel")
        XCTAssertFalse(app.buttons["suggestion-hello-oak"].waitForExistence(timeout: 2), "disabled skill is not suggested")
        for _ in 0..<4 { field.typeText(XCUIKeyboardKey.delete.rawValue) }

        openSkills(app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        closeMenu(app)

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

        openSkills(app)
        XCTAssertTrue(app.staticTexts["/hello-oak"].waitForExistence(timeout: 5))
        app.staticTexts["/hello-oak"].swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.buttons["Delete Skill"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["skillsEmptyState"].waitForExistence(timeout: 5), "skill deleted")
    }
}

final class ResultPageUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    #if os(iOS)
    @MainActor
    func testDismissingAnswerPreservesFollowUpDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["-ScreenshotStage", "answer"]
        app.launch()

        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["dismissAnswer"].exists)
        XCTAssertGreaterThan(app.buttons["copyAnswer"].frame.minX, app.buttons["showSteps"].frame.maxX)
        app.buttons["followUp"].tap()
        let chip = app.descendants(matching: .any)["followUpChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        let field = promptField(app)
        field.typeText("tickets")
        card.swipeRight()
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))
        XCTAssertTrue(chip.exists)
        XCTAssertEqual(field.value as? String, "tickets")
    }
    #endif

    @MainActor
    private func promptField(_ app: XCUIApplication) -> XCUIElement {
        app.textViews["promptField"].exists ? app.textViews["promptField"] : app.textFields["promptField"]
    }

    @MainActor
    private func runPrompt(_ prompt: String, expectedHeading: String, expectedContent: String, in app: XCUIApplication) {
        let field = app.editOmnibox()
        field.typeText(prompt)
        app.buttons["submitButton"].tap()

        let card = app.otherElements["answerCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 15), "task finishes and shows answer card")

        // Dismiss the answer card so the full rendered Markdown result page is clearly visible.
        #if os(iOS)
        card.swipeLeft()
        #else
        app.typeKey(.escape, modifierFlags: [])
        #endif
        XCTAssertTrue(card.waitForNonExistence(timeout: 3))

        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts[expectedHeading].waitForExistence(timeout: 10),
                      "result page displays heading '\(expectedHeading)'")
        let match = web.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS %@", expectedContent)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 10),
                      "result page displays content '\(expectedContent)'")
    }

    @MainActor
    func testResultPagesShowListAndTable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OakHarness", "resultPages"]
        app.launch()

        // Let the harness attach the mock provider.
        Thread.sleep(forTimeInterval: 2.0)

        runPrompt("Gather the top 5 headlines on Hacker News",
                  expectedHeading: "Top 5 Hacker News Headlines",
                  expectedContent: "Show HN: Oak Agentic Browser",
                  in: app)

        runPrompt("List last 3 Atelier Tables, Libretto, Dazzle versions in a table",
                  expectedHeading: "Latest Atelier App Versions",
                  expectedContent: "Atelier Tables",
                  in: app)
    }
}
