import Foundation
import Testing
@testable import Oak

/// A test-only tool that reports who controls the page while the agent runs.
@MainActor
struct ProbeStateTool: AgentTool {
    let spec = ToolSpec(name: "probe_state", description: "test", requiresPageLock: false)
    func run(_ input: JSONValue, context: ToolContext) async throws -> ToolResult {
        .text("state=\(String(describing: context.app!.arbiter.state)) locked=\(context.app!.browser.webView.isUserInputLocked)")
    }
}

@MainActor
@Suite(.serialized)
struct AgentSessionTests {
    static let subscribePage = "data:text/html,<title>News</title><h1>Newsletter</h1><button onclick=\"document.title='Subscribed'\">Subscribe</button>"

    func makeApp(_ provider: MockProvider, maxSteps: Int = 40) -> AppModel {
        let defaults = UserDefaults(suiteName: "oak-tests-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.maxSteps = maxSteps
        let app = AppModel(settings: settings, browser: TestBrowser.make())
        app.session.registry.register(ProbeStateTool())
        app.providerResolver = { provider }
        return app
    }

    @Test func navigateSnapshotClickEndCompletesTheTask() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(Self.subscribePage)], text: "Opening the page."),
            MockProvider.tools([("snapshot", ["mode": "full"]), ("probe_state", [:])]),
            MockProvider.dynamic { conv in
                let ref = MockProvider.ref(in: MockProvider.lastToolResultText(conv), role: "button", name: "Subscribe") ?? "missing"
                return [.toolCall(ToolCall(id: "c3", name: "click", input: ["ref": .string(ref)])), .turnEnded(.toolUse)]
            },
            MockProvider.answer("I clicked **Subscribe**."),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Subscribe to the newsletter")
        #expect(app.arbiter.state == .agent)
        await app.session.waitUntilFinished()

        #expect(app.session.finalAnswer == "I clicked **Subscribe**.")
        #expect(app.browser.title == "Subscribed")
        #expect(app.arbiter.state == .user)
        #expect(!app.browser.webView.isUserInputLocked)
        #expect(app.session.phase == .idle)

        let steps = app.session.transcript.steps
        guard case .userPrompt("Subscribe to the newsletter") = steps.first?.kind else { Issue.record("prompt"); return }
        let calls = steps.compactMap { s -> (String, String, Bool)? in
            if case .toolCall(let n, _, let r, let e) = s.kind { (n, r, e) } else { nil }
        }
        #expect(calls.map(\.0) == ["navigate", "snapshot", "probe_state", "click"])
        #expect(calls.allSatisfy { !$0.2 }, "no tool errors: \(calls)")
        #expect(calls[2].1.contains("state=agent locked=true"), "the agent held control while running")
        #expect(calls[3].1.contains("URL") || calls[3].1.contains("change"))
        guard case .answer = steps.last?.kind else { Issue.record("answer last"); return }
        #expect(steps.contains { if case .thought("Opening the page.") = $0.kind { true } else { false } })

        // The provider saw page content wrapped as data (#15).
        let snapshotRequest = mock.requests[2]
        #expect(MockProvider.lastToolResultText(snapshotRequest.conversation).contains("<page_content source="))
    }

    @Test func parallelReadOnlyCallsProduceOneToolResultTurn() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(Self.subscribePage)]),
            MockProvider.tools([("snapshot", [:]), ("read_text", [:]), ("screenshot", [:])]),
            MockProvider.answer("done"),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Look")
        await app.session.waitUntilFinished()

        let last = try #require(mock.requests.last).conversation
        let resultTurn = try #require(last.messages.last)
        #expect(resultTurn.role == .user)
        #expect(resultTurn.toolResults.count == 3)
        let callIDs = last.messages[last.messages.count - 2].toolCalls.map(\.id)
        #expect(resultTurn.toolResults.map(\.callID) == callIDs, "results come back in call order")
        #expect(resultTurn.toolResults.filter(\.isError).isEmpty)
        #expect(resultTurn.toolResults[2].content.contains { if case .image = $0 { true } else { false } })
    }

    @Test func budgetExhaustionAsksForASummaryAndReturnsControl() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            { conv in
                // The summary turn: an app-level system message, no tools offered.
                let last = conv.messages.last
                return [.textDelta(last?.role == .system ? "Summary: looked twice." : "unexpected"), .turnEnded(.endTurn)]
            },
        ])
        let app = makeApp(mock, maxSteps: 2)
        app.session.start(prompt: "Loop forever")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "Summary: looked twice.")
        #expect(mock.requests.count == 3)
        #expect(mock.requests.last?.tools.isEmpty == true, "summary turn has tools disabled")
        #expect(app.arbiter.state == .user)
    }

    /// Blocks its summary turn until released, ignoring cancellation like a slow server.
    final class SlowSummaryProvider: AgentModelProvider {
        let id = ProviderID.mock("slow")
        let capabilities = ProviderCapabilities(supportsImages: true, contextTokens: 200_000)
        let summaryStarted = AsyncStream<Void>.makeStream()

        func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
            AsyncThrowingStream { c in
                if tools.isEmpty {
                    c.yield(.textDelta("Partial summary"))
                    summaryStarted.continuation.yield()
                } else if conversation.messages.contains(where: { $0.text == "Second" }) {
                    c.yield(.toolCall(ToolCall(id: "q", name: "ask_user", input: ["question": "Which?"])))
                    c.yield(.turnEnded(.toolUse))
                    c.finish()
                } else {
                    c.yield(.toolCall(ToolCall(id: "s", name: "probe_state", input: [:])))
                    c.yield(.turnEnded(.toolUse))
                    c.finish()
                }
            }
        }
    }

    @Test func stopDuringTheBudgetSummaryPostsNothingAndLeavesTheNextTaskAlone() async throws {
        let provider = SlowSummaryProvider()
        let app = makeApp(MockProvider(steps: []), maxSteps: 1)
        app.providerResolver = { provider }
        app.session.start(prompt: "First")
        var started = provider.summaryStarted.stream.makeAsyncIterator()
        await started.next()
        app.session.stop()
        #expect(app.session.finalAnswer == nil)

        app.session.start(prompt: "Second")
        try await waitForQuestion(app)
        #expect(app.session.isRunning, "the stopped task must not end the new one")
        #expect(app.session.finalAnswer == nil)
        #expect(app.arbiter.state == .agent)
        app.session.stop()
        #expect(!app.session.isRunning)
    }

    @Test func aTypedAddressThatFailsSaysSoAndComesBack() async throws {
        let app = makeApp(MockProvider(steps: []))
        app.promptText = "localhost:1/nothing"
        app.submitPrompt()
        #expect(app.promptText.isEmpty)
        for _ in 0..<200 where app.promptError == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(app.promptError?.contains("localhost") == true)
        #expect(app.promptText == "localhost:1/nothing")
    }

    @Test func invalidInputAndUnknownToolsBecomeErrorResults() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tools([("navigate", ["link": "x"]), ("teleport", [:])]),
            MockProvider.answer("ok"),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Go")
        await app.session.waitUntilFinished()
        let results = try #require(mock.requests.last).conversation.messages.last!.toolResults
        #expect(results.count == 2)
        #expect(results.allSatisfy { $0.isError })
        #expect(results[0].joinedText.contains("Invalid input"))
        #expect(results[1].joinedText.contains("Unknown tool"))
    }

    @Test func providerErrorEndsTheTaskWithAMessage() async throws {
        let mock = MockProvider(errors: [0: .authentication("401")], steps: [])
        let app = makeApp(mock)
        app.session.start(prompt: "Go")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer?.contains("Check your API key") == true)
        #expect(app.arbiter.state == .user)
    }

    @Test func confirmActionWaitsForTheUser() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("confirm_action", ["summary": "Place order for 2 mugs"]),
            { conv in [.textDelta(MockProvider.lastToolResultText(conv)), .turnEnded(.endTurn)] },
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Buy mugs")
        for _ in 0..<100 where app.session.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(app.session.pendingConfirmation?.summary == "Place order for 2 mugs")
        #expect(app.session.phase == .waitingForUser)
        app.session.answerConfirmation(true)
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer?.contains("Approved") == true)
        #expect(app.session.lastApprovedConfirmationStep == 1)
    }

    @Test func stopCancelsAndUnlocks() async throws {
        let mock = MockProvider(steps: [MockProvider.tool("ask_user", ["question": "Which size?"])])
        let app = makeApp(mock)
        app.session.start(prompt: "Buy")
        for _ in 0..<100 where app.session.pendingQuestion == nil { try await Task.sleep(for: .milliseconds(20)) }
        app.session.stop()
        #expect(!app.session.isRunning)
        #expect(app.arbiter.state == .user)
        #expect(app.session.pendingQuestion == nil)
    }

    /// Waits until the agent asks its ask_user question.
    func waitForQuestion(_ app: AppModel) async throws {
        for _ in 0..<100 where app.session.pendingQuestion == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(app.session.pendingQuestion != nil)
    }

    @Test func steeringReachesTheModelBeforeItsNextTurn() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("ask_user", ["question": "Which size?"]),
            { conv in
                let steered = conv.messages.contains { $0.role == .user && $0.text.contains("Use the blue one") }
                return [.textDelta(steered ? "steered" : "not steered"), .turnEnded(.endTurn)]
            },
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Buy a mug")
        try await waitForQuestion(app)
        #expect(app.promptText.isEmpty)
        app.promptText = "Use the blue one"
        app.submitPrompt()
        #expect(app.promptText.isEmpty)
        #expect(app.session.pendingSteering == ["Use the blue one"])
        #expect(app.queuedPrompts.isEmpty)
        app.session.answerQuestion("M")
        await app.session.waitUntilFinished()

        #expect(app.session.finalAnswer == "steered")
        #expect(app.session.pendingSteering.isEmpty)
        #expect(mock.requests.count == 2)
        #expect(app.session.transcript.steps.contains { if case .userPrompt("Use the blue one") = $0.kind { true } else { false } })
    }

    @Test func queuedPromptRunsAsAFollowUpAfterTheTask() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("ask_user", ["question": "Which size?"]),
            MockProvider.answer("Bought it."),
            { conv in
                let first = conv.messages.first?.text ?? ""
                let last = conv.messages.last?.text ?? ""
                return [.textDelta("follow-up to \(first): \(last)"), .turnEnded(.endTurn)]
            },
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Buy a mug")
        try await waitForQuestion(app)
        app.promptText = "Now find a saucer"
        app.submitPrompt(queue: true)
        #expect(app.queuedPrompts.map(\.text) == ["Now find a saucer"])
        #expect(app.session.pendingSteering.isEmpty)
        app.session.answerQuestion("M")
        await app.session.waitUntilFinished()

        #expect(app.queuedPrompts.isEmpty)
        #expect(mock.requests.count == 3)
        #expect(app.session.finalAnswer == "follow-up to Buy a mug: Now find a saucer", "same conversation")
        let kinds = app.session.transcript.steps.map(\.kind)
        #expect(kinds.contains { if case .userPrompt("Buy a mug") = $0 { true } else { false } }, "transcript kept")
        #expect(kinds.contains { if case .answer("Bought it.") = $0 { true } else { false } })
        #expect(kinds.contains { if case .userPrompt("Now find a saucer") = $0 { true } else { false } })
        #expect(app.arbiter.state == .user)
    }

    @Test func stopPutsUnsentMessagesBackInThePromptBar() async throws {
        let mock = MockProvider(steps: [MockProvider.tool("ask_user", ["question": "Which size?"])])
        let app = makeApp(mock)
        app.session.start(prompt: "Buy a mug")
        try await waitForQuestion(app)
        app.promptText = "Blue, please"
        app.submitPrompt()
        app.promptText = "Then a saucer"
        app.submitPrompt(queue: true)
        app.session.stop()

        #expect(!app.session.isRunning)
        #expect(app.queuedPrompts.isEmpty)
        #expect(app.session.pendingSteering.isEmpty)
        #expect(app.promptText == "Blue, please\nThen a saucer")
        #expect(mock.requests.count == 1, "nothing ran after Stop")
    }

    @Test func contextHygieneElidesOldSnapshotsAndScreenshotsInBatches() {
        var conv = AgentConversation()
        var names: [String: String] = [:]
        for i in 0..<6 {
            names["s\(i)"] = "snapshot"
            conv.append(AgentMessage(role: .assistant, content: [.toolCall(ToolCall(id: "s\(i)", name: "snapshot", input: [:]))]))
            conv.append(AgentMessage(role: .user, content: [
                .toolResult(ToolResult(callID: "s\(i)", content: [.text("snap \(i)")])),
                .toolResult(ToolResult(callID: "p\(i)", content: [.image(Data([1])), .text("shot \(i)")])),
            ]))
        }
        ContextHygiene().apply(to: &conv, toolNames: names)
        let results = conv.messages.flatMap(\.toolResults)
        let snaps = results.filter { $0.callID.hasPrefix("s") }.map(\.joinedText)
        #expect(snaps == ["[snapshot elided]", "[snapshot elided]", "[snapshot elided]", "snap 3", "snap 4", "snap 5"])
        let shots = results.filter { $0.callID.hasPrefix("p") }
        #expect(shots.filter { $0.content.contains { if case .image = $0 { true } else { false } } }.count == 2)

        // Below the batch threshold nothing changes (stable prefix for caching).
        var small = AgentConversation()
        for i in 0..<5 {
            small.append(AgentMessage(role: .user, content: [.toolResult(ToolResult(callID: "s\(i)", content: [.text("snap \(i)")]))]))
        }
        let before = small
        ContextHygiene().apply(to: &small, toolNames: Dictionary(uniqueKeysWithValues: (0..<5).map { ("s\($0)", "snapshot") }))
        #expect(small == before)
    }

    @Test func navigateIncludesSnapshotAndContextHygieneKeepsHeader() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(Self.subscribePage)]),
            MockProvider.dynamic { conv in
                let result = MockProvider.lastToolResultText(conv)
                let ref = MockProvider.ref(in: result, role: "button", name: "Subscribe") ?? "missing"
                return [.toolCall(ToolCall(id: "c2", name: "click", input: ["ref": .string(ref)])), .turnEnded(.toolUse)]
            },
            MockProvider.answer("Done without extra snapshot."),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Open and subscribe")
        await app.session.waitUntilFinished()

        #expect(app.browser.title == "Subscribed")
        #expect(app.session.finalAnswer == "Done without extra snapshot.")
        #expect(mock.requests.count == 3)

        var conv = AgentConversation()
        var names: [String: String] = [:]
        for i in 0..<6 {
            names["n\(i)"] = "navigate"
            conv.append(AgentMessage(role: .assistant, content: [.toolCall(ToolCall(id: "n\(i)", name: "navigate", input: [:]))]))
            conv.append(AgentMessage(role: .user, content: [
                .toolResult(ToolResult(callID: "n\(i)", content: [.text("Loaded https://example.com/\(i)\n<page_content source=\"x\">\nsnap \(i)\n</page_content>")])),
            ]))
        }
        ContextHygiene().apply(to: &conv, toolNames: names)
        let texts = conv.messages.flatMap(\.toolResults).map(\.joinedText)
        #expect(texts[0] == "Loaded https://example.com/0\n[snapshot elided]")
        #expect(texts[5].contains("snap 5"))
    }

    @Test func initialPageSnapshotIsIncludedWhenPageAlreadyOpen() async throws {
        let mock = MockProvider(steps: [
            MockProvider.dynamic { conv in
                let combined = conv.messages.map(\.text).joined(separator: "\n")
                let ref = MockProvider.ref(in: combined, role: "button", name: "Subscribe") ?? "missing"
                return [.toolCall(ToolCall(id: "c1", name: "click", input: ["ref": .string(ref)])), .turnEnded(.toolUse)]
            },
            MockProvider.answer("Clicked on turn 1."),
        ])
        let app = makeApp(mock)
        try await app.browser.navigate(to: Self.subscribePage)
        app.session.start(prompt: "Click Subscribe")
        await app.session.waitUntilFinished()

        #expect(app.browser.title == "Subscribed")
        #expect(app.session.finalAnswer == "Clicked on turn 1.")
        #expect(mock.requests.count == 2)
    }

    @Test func directURLDetectionAndFollowUpContinuation() async throws {
        #expect(AppModel.directURL(for: "https://example.com/a")?.absoluteString == "https://example.com/a")
        #expect(AppModel.directURL(for: "example.com")?.absoluteString == "https://example.com")
        #expect(AppModel.directURL(for: "news.ycombinator.com/newest")?.absoluteString == "https://news.ycombinator.com/newest")
        #expect(AppModel.directURL(for: "localhost:3000/test")?.absoluteString == "http://localhost:3000/test")
        #expect(AppModel.directURL(for: "summarize this page") == nil)
        #expect(AppModel.directURL(for: "hello") == nil)
        #expect(AppModel.directURL(for: "/claude hello") == nil)

        let mock = MockProvider(steps: [
            MockProvider.answer("First answer."),
            { conv in
                let first = conv.messages.first?.text ?? ""
                let last = conv.messages.last?.text ?? ""
                return [.textDelta("continued \(first) -> \(last)"), .turnEnded(.endTurn)]
            },
        ])
        let app = makeApp(mock)
        app.promptText = "First question"
        app.submitPrompt()
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "First answer.")

        app.beginFollowUp()
        #expect(app.continuingNextPrompt)
        app.promptText = "Second question"
        app.submitPrompt()
        await app.session.waitUntilFinished()
        #expect(!app.continuingNextPrompt)
        #expect(app.session.finalAnswer == "continued First question -> Second question")
    }
}
