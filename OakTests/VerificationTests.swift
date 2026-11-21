import Foundation
import Testing
@testable import Oak

/// The agent is asked to check the result before finishing a task that changed something (#56).
@MainActor
@Suite(.serialized)
struct VerificationTests {
    static let formPage = "data:text/html,<title>Form</title><input aria-label=\"Email\"><button onclick=\"0\">Next</button>"

    private func ok(_ name: String) -> ToolResult { .text(name) }

    @Test func trackerRules() {
        var t = VerificationTracker()
        t.record(name: "click", input: [:], result: ok("click"))
        #expect(!t.needsCheck, "a click without editing a form isn't a submit")
        t.record(name: "type", input: [:], result: ok("type"))
        t.record(name: "press_key", input: ["keys": "Tab"], result: ok("press"))
        #expect(!t.needsCheck)
        t.record(name: "press_key", input: ["keys": "Enter"], result: ok("press"))
        #expect(t.needsCheck)
        t.record(name: "read_text", input: [:], result: ok("read"))
        #expect(!t.needsCheck, "looking at the page clears it")

        t.record(name: "confirm_action", input: [:], result: .error("declined"))
        #expect(!t.needsCheck, "a declined confirmation changes nothing")
        t.record(name: "confirm_action", input: [:], result: ok("approved"))
        #expect(!t.needsCheck, "approval alone changes nothing on the page")
        t.record(name: "click", input: [:], result: ok("click"))
        #expect(t.needsCheck)
        let first = t.shouldNudge(), second = t.shouldNudge()
        #expect(first)
        #expect(!second, "only once per task")

        var s = VerificationTracker()
        s.record(name: "request_secret", input: ["ref": "e1", "submit_ref": "e2"], result: ok("filled"))
        #expect(s.needsCheck)
    }

    private func makeApp(_ provider: MockProvider) -> AppModel {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "oak-tests-\(UUID().uuidString)")!)
        let app = AppModel(settings: settings, browser: TestBrowser.make())
        app.providerResolver = { provider }
        return app
    }

    nonisolated private static func fillAndSend(_ conv: AgentConversation) -> [ProviderEvent] {
        let snap = MockProvider.lastToolResultText(conv)
        let field = MockProvider.ref(in: snap, role: "textbox", name: "Email") ?? "missing"
        let button = MockProvider.ref(in: snap, role: "button", name: "Next") ?? "missing"
        return [.toolCall(ToolCall(id: "t1", name: "type", input: ["ref": .string(field), "text": "ada@example.com"])),
                .toolCall(ToolCall(id: "t2", name: "click", input: ["ref": .string(button)])),
                .turnEnded(.toolUse)]
    }

    @Test func finishingRightAfterSubmittingGetsOneNudge() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(Self.formPage)]),
            MockProvider.tool("snapshot", ["mode": "full"]),
            MockProvider.dynamic(Self.fillAndSend),
            MockProvider.answer("Sent!"),
            MockProvider.tool("read_text"),
            MockProvider.answer("I couldn't confirm it was sent: the page shows no confirmation."),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Send the form as ada@example.com")
        await app.session.waitUntilFinished()

        let calls = app.session.transcript.steps.compactMap { s -> String? in
            if case .toolCall(let n, _, let r, let e) = s.kind { "\(n) error=\(e): \(r)" } else { nil }
        }
        #expect(app.session.finalAnswer == "I couldn't confirm it was sent: the page shows no confirmation.", "\(calls)")
        let nudged = try #require(mock.requests.count > 4 ? mock.requests[4].conversation : nil)
        let last = nudged.messages.suffix(2)
        #expect(last.first?.role == .user)
        #expect(last.last?.role == .system)
        #expect(last.last?.text == VerificationTracker.nudge)
        #expect(mock.requests.count == 6)
    }

    @Test func observingBeforeFinishingMeansNoNudge() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(Self.formPage)]),
            MockProvider.tool("snapshot", ["mode": "full"]),
            MockProvider.dynamic(Self.fillAndSend),
            MockProvider.tool("snapshot"),
            MockProvider.answer("Sent; the form is still showing, no confirmation."),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Send the form")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "Sent; the form is still showing, no confirmation.")
        #expect(mock.requests.count == 5)
        #expect(!mock.requests.contains { $0.conversation.messages.contains { $0.role == .system && $0.text == VerificationTracker.nudge } })
    }
}
