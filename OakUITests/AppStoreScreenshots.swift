import XCTest

// Driven by Assets/App Store/capture.sh; skips in an ordinary test run.
@MainActor
final class AppStoreScreenshots: XCTestCase {
    private static let shots = [
        "01-browsing", "02-answer", "03-steps", "04-result-page", "05-handoff", "06-confirm", "07-skills",
    ]

    private var directory: URL!
    private var language = "en"
    private var only: Set<String> = []
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SCREENSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("run through Assets/App Store/capture.sh")
        }
        directory = URL(fileURLWithPath: path)
        language = environment["SCREENSHOT_LANGUAGE"] ?? "en"
        only = Set((environment["SCREENSHOT_ONLY"] ?? "").split(separator: ",").map(String.init))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func testScreens() throws {
        #if os(iOS)
        XCUIDevice.shared.orientation = .portrait
        #endif
        for shot in Self.shots where only.isEmpty || only.contains(shot) {
            launch(shot)
            stage(shot)
            // Let sheets, the glow and animations settle.
            Thread.sleep(forTimeInterval: 3)
            dismissSystemAlerts()
            try capture(shot)
            app.terminate()
        }
    }

    // MARK: - Steps

    private func launch(_ shot: String) {
        app = XCUIApplication()
        let locale = language == "ja" ? "ja_JP" : "en_US"
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launchArguments += ["-ScreenshotMode", "YES", "-ScreenshotStage", shot, "-ScreenshotAppearance", "light"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the app never opened")
    }

    private func stage(_ shot: String) {
        switch shot {
        case "01-browsing":
            wait(app.otherElements["agentPill"])
        case "02-answer":
            wait(app.otherElements["answerCard"])
        case "03-steps":
            #if os(macOS)
            wait(app.otherElements["taskSidebar"])
            #else
            Thread.sleep(forTimeInterval: 3)
            tap(app.buttons["statusText"])
            #endif
        case "04-result-page":
            wait(app.webViews.staticTexts[localized("Best picks", "おすすめ")], timeout: 15)
        case "05-handoff":
            wait(app.otherElements["handoffBanner"])
        case "06-confirm":
            wait(app.buttons["approveAction"])
        case "07-skills":
            wait(app.staticTexts["/weekly-groceries"])
        default:
            break
        }
    }

    // Asks capture.sh to screenshot the simulator from the host, and waits until it has.
    private func capture(_ name: String) throws {
        let pending = directory.appendingPathComponent("\(name).pending")
        try Data().write(to: pending)
        let deadline = Date().addingTimeInterval(30)
        while FileManager.default.fileExists(atPath: pending.path) {
            XCTAssertLessThan(Date(), deadline, "the host never captured \(name)")
            Thread.sleep(forTimeInterval: 0.2)
        }
        if ProcessInfo.processInfo.environment["SCREENSHOT_HIERARCHY"] != nil {
            try app.debugDescription.write(
                to: directory.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8
            )
        }
    }

    // MARK: - Helpers

    // The handoff asks for notification permission; that alert isn't part of the shot.
    private func dismissSystemAlerts() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.waitForExistence(timeout: 1) else { return }
        let allow = alert.buttons[localized("Allow", "許可")]
        (allow.exists ? allow : alert.buttons.element(boundBy: alert.buttons.count - 1)).tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func localized(_ english: String, _ japanese: String) -> String {
        language == "ja" ? japanese : english
    }

    private func wait(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "missing \(element)")
    }

    private func tap(_ element: XCUIElement) {
        wait(element)
        element.tap()
    }
}
