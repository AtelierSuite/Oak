import Foundation
import Testing
@testable import Oak

@MainActor
struct ControlArbiterTests {
    let pageTool = ToolSpec(name: "click", description: "", requiresPageLock: true)
    let readTool = ToolSpec(name: "snapshot", description: "", requiresPageLock: false)

    @Test func stateMachineLocksAndUnlocksTheWebView() {
        let engine = BrowserEngine(dataStore: .nonPersistent())
        let arbiter = ControlArbiter(browser: engine)
        #expect(arbiter.state == .user)
        #expect(!engine.webView.isUserInputLocked)

        arbiter.beginTask()
        #expect(arbiter.state == .agent)
        #expect(engine.webView.isUserInputLocked)
        #expect(engine.agentHandlesDialogs)
        #expect(arbiter.rejection(for: pageTool) == nil)

        arbiter.beginHandoff(reason: "Use your passkey")
        #expect(arbiter.state == .handoff(reason: "Use your passkey"))
        #expect(!engine.webView.isUserInputLocked)
        #expect(!engine.agentHandlesDialogs, "dialogs show natively while the user has control")
        #expect(arbiter.rejection(for: pageTool)?.contains("user has control") == true)
        #expect(arbiter.rejection(for: readTool) == nil, "read-only tools still run")

        arbiter.endHandoff()
        #expect(arbiter.state == .agent)
        #expect(engine.webView.isUserInputLocked)

        arbiter.endTask()
        #expect(arbiter.state == .user)
        #expect(!engine.webView.isUserInputLocked)
        #expect(arbiter.rejection(for: pageTool) != nil)
    }

    @Test func handoffNeedsATask() {
        let arbiter = ControlArbiter()
        arbiter.beginHandoff(reason: "x")
        #expect(arbiter.state == .user)
    }

    @Test func doneCallsTheHandoffCallback() {
        let arbiter = ControlArbiter()
        var called = false
        arbiter.onHandoffDone = { called = true }
        arbiter.beginTask()
        arbiter.beginHandoff(reason: "x")
        arbiter.userTappedDone()
        #expect(called)
    }

    @Test func stopWorksFromEveryState() async {
        let app = AppModel(browser: BrowserEngine(dataStore: .nonPersistent()))
        app.session.start(prompt: "hello")
        #expect(app.arbiter.state == .agent)
        app.session.stop()
        #expect(app.arbiter.state == .user)

        app.session.start(prompt: "hello again")
        app.arbiter.beginHandoff(reason: "x")
        app.session.stop()
        #expect(app.arbiter.state == .user)
        #expect(!app.browser.webView.isUserInputLocked, "the page is usable after Stop")
    }
}
