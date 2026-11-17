import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct HandoffTests {
    func makeApp() async throws -> AppModel {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-h-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML("<title>Gate</title><button id=go>Verify</button>", baseURL: URL(string: "https://gate.test/"))
        app.arbiter.beginTask()
        return app
    }

    @Test func conditionMetReturnsOkAndRelocks() async throws {
        let app = try await makeApp()
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(700))
            #expect(app.arbiter.state == .handoff(reason: "Verify"))
            #expect(!app.browser.webView.isUserInputLocked, "the user can interact during a handoff")
            // Page tools are rejected while the user has control.
            let r = await app.session.registry.run(ToolCall(id: "x", name: "click", input: ["ref": "e1"]), app: app)
            #expect(r.isError && r.joinedText.contains("user has control"))
            _ = try await app.browser.bridge.evaluate("const d = document.createElement('p'); d.id = 'done'; document.body.append(d); return 1;")
        }
        let result = try await app.handoff.handoff(reason: "Verify", until: [.selectorExists("#done")], timeout: 20)
        #expect(result.status == .ok)
        #expect(result.matchedCondition == "selectorExists=#done")
        #expect(result.url == "https://gate.test/")
        #expect(app.arbiter.state == .agent)
        #expect(app.browser.webView.isUserInputLocked)
    }

    @Test func doneReturnsUserDone() async throws {
        let app = try await makeApp()
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(500))
            app.arbiter.userTappedDone()
        }
        let result = try await app.handoff.handoff(reason: "Approve in Authenticator", until: [.selectorExists("#never")], timeout: 20)
        #expect(result.status == .userDone)
        #expect(result.json["status"] == "user_done")
        #expect(app.arbiter.state == .agent)
    }

    @Test func timeoutReturnsTimeout() async throws {
        let app = try await makeApp()
        let started = ContinuousClock.now
        let result = try await app.handoff.handoff(reason: "x", until: [.urlMatches("never")], timeout: 1)
        #expect(result.status == .timeout)
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func cancellationEndsTheWait() async throws {
        let app = try await makeApp()
        let task = Task { @MainActor in try await app.handoff.handoff(reason: "x", until: [.selectorExists("#never")], timeout: 60) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func toolResultNeverContainsTypedText() async throws {
        let app = try await makeApp()
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(400))
            _ = try await app.browser.bridge.evaluate("document.title = 'Typed: hunter2'; return 1;")
            app.arbiter.userTappedDone()
        }
        let r = try await HandoffTools.requestUserAction.run(["reason": "x", "until": ["selector_exists": "#never"], "timeout_s": 30],
                                                              context: ToolContext(callID: "c", app: app))
        let json = try JSONValue.parse(r.joinedText)
        #expect(Set(json.objectValue?.keys ?? [:].keys) == ["status", "url", "title", "matched_condition"])
    }
}
