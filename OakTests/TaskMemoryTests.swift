import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct TaskMemoryTests {
    func makeApp(_ provider: MockProvider) -> AppModel {
        let defaults = UserDefaults(suiteName: "oak-mem-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.historyRetention = .off
        let app = AppModel(
            settings: settings,
            browser: TestBrowser.make(),
            skills: SkillStore(root: FileManager.default.temporaryDirectory.appending(path: "mem-skills-\(UUID().uuidString)")),
            history: TaskHistoryStore(root: FileManager.default.temporaryDirectory.appending(path: "mem-hist-\(UUID().uuidString)"))
        )
        app.providerResolver = { provider }
        return app
    }

    @Test func planAndNotesUpdateSessionAndSurviveContextHygiene() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("update_plan", ["items": [
                ["text": "Search flights", "status": "completed"],
                ["text": "Compare fares", "status": "in_progress"],
                ["text": "Summarize options", "status": "pending"],
            ]]),
            MockProvider.tool("note", ["text": "Nonstop fare is $420 on Air Oak."]),
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            MockProvider.tool("snapshot"),
            MockProvider.answer("Done comparing."),
        ])
        let app = makeApp(mock)
        try await app.browser.loadHTML("<title>Flights</title><button>Search</button>", baseURL: URL(string: "https://flights.example.com"))
        app.session.start(prompt: "Compare flights")
        await app.session.waitUntilFinished()

        #expect(app.session.plan.count == 3)
        #expect(app.session.plan[0].status == .completed)
        #expect(app.session.plan[1].status == .inProgress)
        #expect(app.session.notes == ["Nonstop fare is $420 on Air Oak."])

        // After 6 snapshots, ContextHygiene elided older snapshots, yet the final model turn still saw plan + notes.
        let lastRequest = try #require(mock.requests.last)
        let elidedCount = lastRequest.conversation.messages.flatMap(\.toolResults)
            .filter { $0.joinedText == ContextHygiene.snapshotElided }.count
        #expect(elidedCount > 0, "older snapshots were elided")
        let trailingSystem = try #require(lastRequest.conversation.messages.last)
        #expect(trailingSystem.role == .system)
        #expect(trailingSystem.text.contains("Compare fares"))
        #expect(trailingSystem.text.contains("Nonstop fare is $420 on Air Oak."))
        // Stored conversation stays append-only so Claude prompt caching isn't broken.
        #expect(!app.session.conversation.messages.contains { $0.role == .system && $0.text.hasPrefix(TaskMemory.scratchpadPrefix) })
    }

    @Test func claudeNeverClearsPlanOrNoteToolResults() {
        #expect(ClaudeRequestBuilder.neverClearTools.contains("update_plan"))
        #expect(ClaudeRequestBuilder.neverClearTools.contains("note"))
        #expect(SystemPrompt.text.contains("update_plan"))
        #expect(SystemPrompt.text.contains("note"))
    }

    @Test func secretsAndTokensAreRedactedFromPlanAndNotes() {
        let session = AgentSession()
        session.redactor.add(secret: Array("MyPass!234".utf8))
        session.updatePlan([PlanItem(text: "Use MyPass!234 on login", status: .inProgress)])
        session.appendNote("Auth header Bearer secretToken12345678 and MyPass!234")

        #expect(!session.plan[0].text.contains("MyPass!234"))
        #expect(session.plan[0].text.contains(Redactor.marker))
        #expect(!session.notes[0].contains("MyPass!234"))
        #expect(!session.notes[0].contains("secretToken12345678"))
        #expect(session.notes[0].contains("[REDACTED TOKEN]"))
    }

    @Test func appleCompactionPreservesPlanAndNotesAcrossRestarts() async throws {
        let compactor = AppleContextCompactor(contextTokens: 4096, fixedTokens: 1800)
        var prompts: [String] = []
        let box = AppleCompactionTests.FakeSessions()
        let count = Counter()
        try await AppleCompaction.run(
            task: "Compare 10 items",
            history: [],
            compactor: compactor,
            executor: { call in
                if call.name == "update_plan" { return .text("Plan updated", callID: call.id) }
                if call.name == "note" { return .text("Saved note", callID: call.id) }
                return .text("Item \(call.id): " + String(repeating: "details ", count: 350), callID: call.id)
            },
            isContextOverflow: { $0 as? ProviderError == .contextOverflow },
            session: { prompt, executor in
                box.prompts.withLock { $0.append(prompt) }
                if count.value == 0 {
                    _ = try await executor(ToolCall(id: "p1", name: "update_plan", input: ["items": [
                        ["text": "Inspect items", "status": "in_progress"],
                    ]]))
                    _ = try await executor(ToolCall(id: "n1", name: "note", input: ["text": "Best price found: $19.99"]))
                }
                while count.value < 10 {
                    count.increment()
                    _ = try await executor(ToolCall(id: "r\(count.value)", name: "read_text", input: [:]))
                }
            }
        )
        prompts = box.prompts.withLock { $0 }
        #expect(prompts.count > 1, "compaction occurred")
        let lastPrompt = try #require(prompts.last)
        #expect(lastPrompt.contains("Inspect items"))
        #expect(lastPrompt.contains("Best price found: $19.99"))
    }
}
