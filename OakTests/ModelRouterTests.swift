import Foundation
import FoundationModels
import Synchronization
import Testing
@testable import Oak

final class Counter: Sendable {
    private let m = Mutex(0)
    func increment() { m.withLock { $0 += 1 } }
    var value: Int { m.withLock { $0 } }
}

/// A scripted provider that runs tools inside its own loop, like Foundation Models.
final class MockLoopingProvider: ToolExecutingProvider, Sendable {
    let id: ProviderID = .apple(.onDevice)
    let capabilities = ProviderCapabilities(supportsImages: false, contextTokens: 4096, supportsEffort: false, prefersCompactSnapshots: true)
    let calls: [(String, JSONValue)]
    let answer: String
    private let seen = Mutex<[ToolResult]>([])
    var results: [ToolResult] { seen.withLock { $0 } }

    init(calls: [(String, JSONValue)], answer: String) {
        self.calls = calls
        self.answer = answer
    }

    func isAvailable() async -> Availability { .available }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
        AsyncThrowingStream { c in c.yield(.textDelta("summary")); c.yield(.turnEnded(.endTurn)); c.finish() }
    }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String,
                 executor: @escaping ToolExecutor) -> AsyncThrowingStream<ProviderEvent, Error> {
        let calls = self.calls, answer = self.answer
        return AsyncThrowingStream { c in
            Task {
                do {
                    for (i, call) in calls.enumerated() {
                        let r = try await executor(ToolCall(id: "fm_\(i)", name: call.0, input: call.1))
                        self.seen.withLock { $0.append(r) }
                    }
                    c.yield(.textDelta(answer))
                    c.yield(.turnEnded(.endTurn))
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
        }
    }
}

@MainActor
@Suite(.serialized)
struct ModelRouterTests {
    static let noEffectPage = "data:text/html,<title>Stuck</title><button>Does nothing</button>"

    func settings(_ policy: EscalationPolicy = .askFirst, primary: PrimaryModel = .appleAutomatic) -> SettingsStore {
        let s = SettingsStore(defaults: UserDefaults(suiteName: "oak-router-\(UUID().uuidString)")!,
                              keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.escalationPolicy = policy
        s.primaryModel = primary
        return s
    }

    func app(apple: (any AgentModelProvider)?, claude: MockProvider?, policy: EscalationPolicy,
             ask: ModelRouter.EscalationAnswer = .cancel) -> (AppModel, Counter) {
        let s = settings(policy)
        let app = AppModel(settings: s, browser: TestBrowser.make())
        let asked = Counter()
        app.router = ModelRouter(settings: s, appleFactory: { _ in
            apple.map { .success($0) } ?? .failure(.unavailable("Apple Intelligence is turned off in Settings."))
        }, claudeFactory: { claude })
        app.router.askUser = { _, _ in asked.increment(); return ask }
        return (app, asked)
    }

    // MARK: Availability fallback

    @Test func appleUnavailableFallsBackToClaudeWithAOneTimeNotice() async {
        let claude = MockProvider(name: "claude", steps: [])
        let s = settings()
        let router = ModelRouter(settings: s, appleFactory: { _ in .failure(.unavailable("Apple Intelligence is turned off in Settings.")) },
                                 claudeFactory: { claude })
        let first = await router.initialProvider()
        #expect(first.provider?.id == .mock("claude"))
        #expect(first.notice?.contains("using Claude") == true)
        let second = await router.initialProvider()
        #expect(second.provider != nil)
        #expect(second.notice == nil, "the notice is shown once")
    }

    @Test func appleUnavailableWithoutClaudeExplainsSetup() async {
        let router = ModelRouter(settings: settings(), appleFactory: { _ in .failure(.unavailable("No AI.")) }, claudeFactory: { nil })
        let sel = await router.initialProvider()
        #expect(sel.provider == nil)
        #expect(sel.error?.contains("Claude API key") == true)
    }

    // MARK: Context overflow in each policy

    @Test(arguments: [EscalationPolicy.automatic, .askFirst, .never])
    func contextOverflowEscalatesPerPolicy(_ policy: EscalationPolicy) async throws {
        let apple = MockProvider(name: "apple", id: .apple(.onDevice), errors: [0: .contextOverflow], steps: [])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Finished on Claude.")])
        let (app, asked) = app(apple: apple, claude: claude, policy: policy, ask: .once)
        app.session.start(prompt: "Summarize this huge page")
        await app.session.waitUntilFinished()
        switch policy {
        case .automatic:
            #expect(app.session.finalAnswer == "Finished on Claude.")
            #expect(asked.value == 0)
        case .askFirst:
            #expect(app.session.finalAnswer == "Finished on Claude.")
            #expect(asked.value == 1)
        case .never:
            #expect(app.session.finalAnswer?.contains("can't be finished on-device") == true)
            #expect(claude.turnCount == 0)
        }
        if policy != .never {
            let handover = try #require(claude.requests.first).conversation.messages.first?.text ?? ""
            #expect(handover.contains("Original task: Summarize this huge page"))
            #expect(handover.contains("Current URL:"))
            #expect(app.session.transcript.steps.contains { if case .providerSwitch = $0.kind { true } else { false } })
        }
    }

    @Test func askFirstCancelStopsAndAlwaysFlipsThePolicy() async throws {
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("ok"), MockProvider.answer("ok")])
        let (cancelApp, _) = app(apple: MockProvider(name: "apple", id: .apple(.onDevice), errors: [0: .contextOverflow], steps: []),
                                 claude: claude, policy: .askFirst, ask: .cancel)
        cancelApp.session.start(prompt: "x")
        await cancelApp.session.waitUntilFinished()
        #expect(cancelApp.session.finalAnswer?.contains("chose not to continue") == true)

        let (alwaysApp, _) = app(apple: MockProvider(name: "apple", id: .apple(.onDevice), errors: [0: .contextOverflow], steps: []),
                                 claude: claude, policy: .askFirst, ask: .always)
        alwaysApp.session.start(prompt: "x")
        await alwaysApp.session.waitUntilFinished()
        #expect(alwaysApp.settings.escalationPolicy == .automatic)
    }

    // MARK: No progress

    @Test(arguments: [EscalationPolicy.automatic, .askFirst, .never])
    func noProgressEscalatesPerPolicy(_ policy: EscalationPolicy) async throws {
        // Apple keeps clicking a button that does nothing.
        let clickStuck = MockProvider.dynamic { conv in
            let ref = MockProvider.ref(in: conv.messages.flatMap(\.toolResults).map(\.joinedText).joined(separator: "\n"),
                                       role: "button", name: "Does nothing") ?? "e1"
            return [.toolCall(ToolCall(id: "c\(conv.messages.count)", name: "click", input: ["ref": .string(ref)])), .turnEnded(.toolUse)]
        }
        let apple = MockProvider(name: "apple", id: .apple(.onDevice), steps: [
            MockProvider.tool("navigate", ["url": .string(Self.noEffectPage)]),
            MockProvider.tool("snapshot", ["mode": "full"]),
            clickStuck, clickStuck, clickStuck, MockProvider.answer("Apple gave up"),
        ])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Claude finished it.")])
        let (app, asked) = app(apple: apple, claude: claude, policy: policy, ask: .once)
        app.session.start(prompt: "Press the button until something happens")
        await app.session.waitUntilFinished()
        switch policy {
        case .automatic, .askFirst:
            #expect(app.session.finalAnswer == "Claude finished it.")
            #expect(asked.value == (policy == .askFirst ? 1 : 0))
            #expect(apple.turnCount == 5, "escalated right after the third no-effect click")
        case .never:
            #expect(app.session.finalAnswer?.contains("isn't making progress") == true)
        }
    }

    @Test func noProgressInsideAFoundationModelsStyleLoopEscalates() async throws {
        let looping = MockLoopingProvider(calls: [
            ("navigate", ["url": .string(Self.noEffectPage)]),
            ("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 1]),
            ("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 1]),
            ("snapshot", [:]),
        ], answer: "never reached")
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Claude took over.")])
        let (app, _) = app(apple: looping, claude: claude, policy: .automatic)
        app.session.start(prompt: "Wait for the thing")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "Claude took over.")
        #expect(looping.results.count == 2, "the third call threw (no progress) instead of returning; snapshot never ran")
        let names = app.session.transcript.steps.compactMap { if case .toolCall(let n, _, _, _) = $0.kind { n } else { nil } }
        #expect(names == ["navigate", "wait_for", "wait_for"], "every Foundation Models tool call went through the registry")
    }

    @Test func skillOrSlashClaudeForcesClaude() async {
        let apple = MockProvider(name: "apple", id: .apple(.onDevice), steps: [MockProvider.answer("apple")])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("claude")])
        let (app, _) = app(apple: apple, claude: claude, policy: .never)
        app.session.start(prompt: "/claude do it")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "claude")
        #expect(claude.requests.first?.conversation.messages.first?.text == "do it")
    }

    // MARK: Foundation Models schemas

    @Test func everyToolSpecConvertsToAGenerationSchema() throws {
        let registry = AgentSession().registry
        for spec in registry.specs(for: ProviderCapabilities(supportsImages: true, contextTokens: 0, supportsEffort: false)) {
            _ = try AppleSchema.generationSchema(for: spec)
            let tool = try BridgedTool(spec: spec, executor: { _ in .text("x") })
            #expect(tool.name == spec.name)
        }
    }

    @Test func progressMonitorSignals() {
        var m = ProgressMonitor()
        #expect(m.record(name: "click", result: .error("covered")) == nil)
        #expect(m.record(name: "click", result: .error("covered")) != nil)
        var n = ProgressMonitor()
        var noEffect = ToolResult.text("No visible change.")
        noEffect.noEffect = true
        #expect(n.record(name: "click", result: noEffect) == nil)
        #expect(n.record(name: "type", result: noEffect) == nil)
        #expect(n.record(name: "click", result: noEffect) != nil)
    }
}

/// A light live check on Apple's on-device model (#9). Opt-in, so routine test runs don't call
/// the model: `TEST_RUNNER_OAK_APPLE_LIVE=1 xcodebuild test …`. Runs only where the model is available.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OAK_APPLE_LIVE"] == "1"
                              && AppleProvider.availability(.onDevice) == .available))
struct AppleLiveTests {
    @Test func subscribeTaskOnAppleAlone() async throws {
        let s = SettingsStore(defaults: UserDefaults(suiteName: "oak-apple-\(UUID().uuidString)")!,
                              keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.primaryModel = .appleOnDevice
        s.escalationPolicy = .never
        let app = AppModel(settings: s, browser: TestBrowser.make())
        app.router = ModelRouter(settings: s, claudeFactory: { nil })
        try await app.browser.loadHTML("""
            <title>Newsletter</title><h1>Weekly news</h1><p>Get the newsletter.</p>
            <button onclick="document.title='Subscribed'; this.textContent='Thanks!'">Subscribe</button>
            """, baseURL: URL(string: "https://news.test/"))
        app.session.start(prompt: "Click the Subscribe button on this page.")
        await app.session.waitUntilFinished()
        let steps = app.session.transcript.steps.map { "\($0.kind)" }.joined(separator: "\n")
        print("OAK_APPLE_LIVE answer=\(app.session.finalAnswer ?? "nil")\n\(steps)")
        #expect(app.browser.title == "Subscribed", "transcript:\n\(steps)")
        #expect(app.session.activeProvider == .apple(.onDevice))
    }
}
