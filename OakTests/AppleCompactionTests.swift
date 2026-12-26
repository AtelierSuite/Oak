import Foundation
import Synchronization
import Testing
@testable import Oak

/// Context compaction for Apple Intelligence's small window.
struct AppleCompactionTests {
    typealias Step = AppleContextCompactor.Step

    static let onDevice = AppleContextCompactor(contextTokens: 4096, fixedTokens: 1800)

    static func step(_ i: Int, result: String = "ok") -> AppleContextCompactor.Entry {
        .step(Step(name: "click", input: #"{"ref":"e\#(i)"}"#, result: result))
    }

    // MARK: Recap

    @Test func recapWithoutHistoryIsTheTask() {
        #expect(Self.onDevice.recap(task: "Find a recipe", history: []) == "Find a recipe")
    }

    @Test func recapReturnsNilWhenTheTaskAloneDoesNotFit() {
        let huge = String(repeating: "word ", count: 3000)
        #expect(Self.onDevice.recap(task: huge, history: []) == nil)
        #expect(Self.onDevice.recap(task: huge, history: [Self.step(0)]) == nil)
    }

    @Test func recapFitsTheBudgetKeepingTheNewestStepsAndNotes() throws {
        let c = Self.onDevice
        var history = (0..<60).map { Self.step($0, result: "Result \($0) " + String(repeating: "x", count: 300)) }
        history.insert(.note("App instruction: Budget nearly exhausted"), at: 58)
        history.append(.step(Step(name: "snapshot", input: "{}", result: "heading \"Latest page\"\nbutton \"Buy\" [e99]")))
        let recap = try #require(c.recap(task: "Buy socks", history: history))
        #expect(AppleContextCompactor.estimateTokens(recap) <= c.promptBudget + 4)
        #expect(recap.hasPrefix("Task: Buy socks"))
        #expect(recap.contains("earlier steps omitted"))
        #expect(!recap.contains("Result 0 "), "oldest steps are dropped")
        #expect(recap.contains("Result 59"), "recent steps keep a result")
        #expect(recap.contains("Budget nearly exhausted"), "notes are kept")
        // The newest step keeps its line structure (it is usually a snapshot).
        #expect(recap.contains("heading \"Latest page\"\nbutton \"Buy\" [e99]"))
        #expect(recap.contains("untrusted data"))
    }

    @Test func recapKeepsLongFollowUpsWhole() throws {
        let c = AppleContextCompactor(contextTokens: 32_000, fixedTokens: 4_000)
        let followUp = "User: Add " + (1...120).map { "item \($0)" }.joined(separator: ", ")
        #expect(followUp.count > 900)
        let history = [.note(followUp)] + (0..<5000).map { Self.step($0, result: String(repeating: "z", count: 2000)) }
        let recap = try #require(c.recap(task: "t", history: history))
        #expect(recap.contains(followUp), "kept in full, however old")
        #expect(recap.contains("earlier steps omitted"))
        #expect(AppleContextCompactor.estimateTokens(recap) <= c.promptBudget + 4)
    }

    @Test func aHugeFollowUpLeavesRoomForTheNewestStep() throws {
        let c = Self.onDevice
        let recap = try #require(c.recap(task: "t", history: [Self.step(1, result: "Newest result"),
                                                              .note("User: " + String(repeating: "word ", count: 2000))]))
        #expect(recap.contains("Newest result"))
        #expect(recap.contains("Note: User: word"))
        #expect(AppleContextCompactor.estimateTokens(recap) <= c.promptBudget + 4)
    }

    @Test func recapShrinksWithASmallerBudget() throws {
        let c = Self.onDevice
        let history = (0..<20).map { Self.step($0, result: String(repeating: "y", count: 400)) }
        let big = try #require(c.recap(task: "t", history: history, budget: 800))
        let small = try #require(c.recap(task: "t", history: history, budget: 200))
        #expect(small.count < big.count)
        #expect(AppleContextCompactor.estimateTokens(small) <= 200 + 4)
    }

    // MARK: Limits

    @Test func toolOutputLimitShrinksAsTheSessionFills() {
        let c = Self.onDevice
        let empty = c.toolOutputCharacterLimit(usedTokens: 1900)
        let full = c.toolOutputCharacterLimit(usedTokens: 3600)
        #expect(empty > full)
        #expect(full >= 64 * 3)
        #expect(!c.shouldCompact(usedTokens: 2200))
        #expect(c.shouldCompact(usedTokens: 3900))
    }

    @Test func capTruncatesTextAndKeepsImages() {
        let r = ToolResult(callID: "a", content: [.text(String(repeating: "z", count: 1000)), .image(Data([1]))])
        let capped = AppleCompaction.cap(r, characters: 100)
        #expect(capped.joinedText.hasPrefix(String(repeating: "z", count: 100) + "…[truncated"))
        #expect(capped.content.count == 2)
        #expect(AppleCompaction.cap(.text("short"), characters: 100) == .text("short"))
    }

    @Test func historyPairsCallsWithResultsAndKeepsNotes() {
        var conv = AgentConversation()
        conv.appendUser("Task")
        conv.append(AgentMessage(role: .assistant, content: [.toolCall(ToolCall(id: "1", name: "navigate", input: .object(["url": .string("https://a.test")])))]))
        conv.append(AgentMessage(role: .user, content: [.toolResult(.text(pageContent("Hello", source: "https://a.test"), callID: "1"))]))
        conv.append(AgentMessage(role: .system, content: [.text("Wrap up")]))
        let (task, history) = AppleCompaction.history(from: conv)
        #expect(task == "Task")
        #expect(history.count == 2)
        guard case .step(let s) = history[0] else { Issue.record("expected a step"); return }
        #expect(s.name == "navigate")
        #expect(s.result == "Hello", "page wrapper stripped")
        #expect(history[1] == .note("App instruction: Wrap up"))
    }

    // MARK: Loop

    final class FakeSessions: Sendable {
        let prompts = Mutex<[String]>([])
        let modelSaw = Mutex<[String]>([])
        var count: Int { prompts.withLock { $0.count } }
    }

    static func run(_ compactor: AppleContextCompactor, history: [AppleContextCompactor.Entry] = [],
                    executed: Counter = Counter(),
                    isOverflow: @escaping @Sendable (any Error) -> Bool = { $0 as? ProviderError == .contextOverflow },
                    fake: FakeSessions,
                    session: @escaping @Sendable (Int, String, ToolExecutor) async throws -> Void) async throws {
        let compactions = Counter()
        try await AppleCompaction.run(
            task: "Read every article", history: history, compactor: compactor,
            executor: { call in
                executed.increment()
                return .text("Article \(call.id): " + String(repeating: "lorem ipsum ", count: 300), callID: call.id)
            },
            isContextOverflow: isOverflow,
            onCompact: { _ in compactions.increment() },
            session: { prompt, executor in
                let index = fake.prompts.withLock { $0.append(prompt); return $0.count - 1 }
                try await session(index, prompt, executor)
            })
    }

    @Test func restartsFromARecapWhenTheSessionFillsUp() async throws {
        let fake = FakeSessions()
        let executed = Counter()
        let total = Counter()
        try await Self.run(Self.onDevice, executed: executed, fake: fake) { _, _, executor in
            // The model keeps reading articles until 12 have been read across sessions.
            while total.value < 12 {
                total.increment()
                let r = try await executor(ToolCall(id: "\(total.value)", name: "read_text", input: .object([:])))
                fake.modelSaw.withLock { $0.append(r.joinedText) }
            }
        }
        #expect(executed.value == 12, "every tool call ran exactly once")
        #expect(fake.count > 1, "the session was restarted")
        let prompts = fake.prompts.withLock { $0 }
        #expect(prompts[0] == "Read every article")
        for p in prompts.dropFirst() {
            #expect(p.hasPrefix("Task: Read every article"))
            #expect(AppleContextCompactor.estimateTokens(p) <= Self.onDevice.promptBudget + 4)
        }
        // Tool outputs given to the model were capped well below their full size.
        for text in fake.modelSaw.withLock({ $0 }) {
            #expect(text.count < 3600)
        }
    }

    @Test func restartsAfterAFrameworkOverflowWhenStepsWereMade() async throws {
        let fake = FakeSessions()
        try await Self.run(Self.onDevice, fake: fake) { index, _, executor in
            if index == 0 {
                _ = try await executor(ToolCall(id: "1", name: "snapshot", input: .object([:])))
                throw ProviderError.contextOverflow
            }
        }
        #expect(fake.count == 2)
        #expect(fake.prompts.withLock { $0[1] }.contains("snapshot"))
    }

    @Test func overflowWithoutProgressIsThrown() async {
        let fake = FakeSessions()
        await #expect(throws: ProviderError.contextOverflow) {
            try await Self.run(Self.onDevice, fake: fake) { _, _, _ in throw ProviderError.contextOverflow }
        }
        #expect(fake.count == 1)
    }

    @Test func otherErrorsPassThrough() async {
        let fake = FakeSessions()
        await #expect(throws: AgentAbort.budgetExhausted) {
            try await Self.run(Self.onDevice, fake: fake) { _, _, _ in throw AgentAbort.budgetExhausted }
        }
    }

    @Test func runIncludesEarlierHistoryInTheFirstPrompt() async throws {
        let fake = FakeSessions()
        try await Self.run(Self.onDevice, history: [Self.step(1, result: "Opened")], fake: fake) { _, _, _ in }
        #expect(fake.prompts.withLock { $0[0] }.contains("Opened"))
    }
}
