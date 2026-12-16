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
    let id: ProviderID = .apple
    let capabilities = AppleProvider.configuration(vision: false, context: 4096)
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

    func settings(primary: PrimaryModel = .applePrivateCloud) -> SettingsStore {
        let s = SettingsStore(defaults: UserDefaults(suiteName: "oak-router-\(UUID().uuidString)")!,
                              keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.primaryModel = primary
        return s
    }

    func app(apple: (any AgentModelProvider)?, claude: MockProvider?, primary: PrimaryModel = .applePrivateCloud) -> AppModel {
        let s = settings(primary: primary)
        let app = AppModel(settings: s, browser: TestBrowser.make())
        app.router = ModelRouter(settings: s, appleFactory: {
            apple.map { .success($0) } ?? .failure(.unavailable("Private Cloud Compute is unavailable."))
        }, claudeFactory: { claude })
        return app
    }

    // MARK: One model per task

    @Test func pccUnavailableDoesNotFallBackToClaude() async {
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("claude")])
        let router = ModelRouter(settings: settings(), appleFactory: { .failure(.unavailable("No PCC.")) },
                                 claudeFactory: { claude })
        let sel = await router.provider()
        #expect(sel.provider == nil)
        #expect(sel.error?.contains("No PCC.") == true)
    }

    @Test func claudeWithoutKeyDoesNotFallBackToApple() async {
        let apple = MockProvider(name: "apple", id: .apple, steps: [])
        let router = ModelRouter(settings: settings(primary: .claude), appleFactory: { .success(apple) }, claudeFactory: { nil })
        let sel = await router.provider()
        #expect(sel.provider == nil)
        #expect(sel.error?.contains("API key") == true)
    }

    @Test(arguments: [PrimaryModel.applePrivateCloud, .claude])
    func tasksRunOnlyOnTheSelectedModel(_ primary: PrimaryModel) async {
        let apple = MockProvider(name: "apple", id: .apple, steps: [MockProvider.answer("apple")])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("claude")])
        let app = app(apple: apple, claude: claude, primary: primary)
        app.session.start(prompt: "Do it")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == (primary == .claude ? "claude" : "apple"))
        #expect(apple.turnCount == (primary == .claude ? 0 : 1))
        #expect(claude.turnCount == (primary == .claude ? 1 : 0))
    }

    @Test func contextOverflowStopsWithoutSwitchingModels() async {
        let apple = MockProvider(name: "apple", id: .apple, errors: [0: .contextOverflow], steps: [])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Finished on Claude.")])
        let app = app(apple: apple, claude: claude)
        app.session.start(prompt: "Summarize this huge page")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer != "Finished on Claude.")
        #expect(claude.turnCount == 0)
    }

    @Test func followUpOnAnotherModelStartsAFreshConversation() async throws {
        let apple = MockProvider(name: "apple", id: .apple, steps: [MockProvider.answer("apple")])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("claude")])
        let app = app(apple: apple, claude: claude)
        app.session.start(prompt: "First")
        await app.session.waitUntilFinished()
        app.settings.primaryModel = .claude
        app.session.start(prompt: "Second", continuing: true)
        await app.session.waitUntilFinished()
        let messages = try #require(claude.requests.first).conversation.messages
        #expect(messages.map(\.text) == ["Second"])
    }

    // MARK: No progress

    @Test func noProgressStopsTheTask() async throws {
        let clickStuck = MockProvider.dynamic { conv in
            let ref = MockProvider.ref(in: conv.messages.flatMap(\.toolResults).map(\.joinedText).joined(separator: "\n"),
                                       role: "button", name: "Does nothing") ?? "e1"
            return [.toolCall(ToolCall(id: "c\(conv.messages.count)", name: "click", input: ["ref": .string(ref)])), .turnEnded(.toolUse)]
        }
        let apple = MockProvider(name: "apple", id: .apple, steps: [
            MockProvider.tool("navigate", ["url": .string(Self.noEffectPage)]),
            MockProvider.tool("snapshot", ["mode": "full"]),
            clickStuck, clickStuck, clickStuck, MockProvider.answer("Apple gave up"),
        ])
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Claude finished it.")])
        let app = app(apple: apple, claude: claude)
        app.session.start(prompt: "Press the button until something happens")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer?.contains("wasn't making progress") == true)
        #expect(apple.turnCount == 5, "stopped right after the third no-effect click")
        #expect(claude.turnCount == 0)
    }

    @Test func noProgressInsideAFoundationModelsStyleLoopStops() async throws {
        let looping = MockLoopingProvider(calls: [
            ("navigate", ["url": .string(Self.noEffectPage)]),
            ("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 1]),
            ("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 1]),
            ("snapshot", [:]),
        ], answer: "never reached")
        let claude = MockProvider(name: "claude", steps: [MockProvider.answer("Claude took over.")])
        let app = app(apple: looping, claude: claude)
        app.session.start(prompt: "Wait for the thing")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer?.contains("wasn't making progress") == true)
        #expect(claude.turnCount == 0)
        #expect(looping.results.count == 2, "the third call threw (no progress) instead of returning; snapshot never ran")
        let names = app.session.transcript.steps.compactMap { if case .toolCall(let n, _, _, _) = $0.kind { n } else { nil } }
        #expect(names == ["navigate", "wait_for", "wait_for"], "every Foundation Models tool call went through the registry")
    }

    /// Compare the previous full snapshot path with the current PCC default on the same WKWebView.
    /// Report medians for local measurements only. Host scheduling makes wall-time assertions flaky.
    @Test func pccObservationCostAndOffscreenRecovery() async throws {
        let engine = TestBrowser.make()
        let buttons = (1...800).map { "<button>Product \($0)</button>" }.joined()
        try await engine.loadHTML("""
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>button { display: block; height: 40px }</style>\(buttons)
            """, baseURL: Fixtures.baseURL)
        let provider = MockLoopingProvider(calls: [
            ("find", ["role": "button", "name": "Product 800"]),
            ("snapshot", ["mode": "full"])
        ], answer: "Located the product.")
        let app = AppModel(browser: engine)
        app.providerResolver = { provider }
        app.session.start(prompt: "Find Product 800.")
        await app.session.waitUntilFinished()
        let initial = try #require(app.session.conversation.messages.first { $0.text.hasPrefix(AgentSession.initialPagePrefix) })
        #expect(initial.text.contains("compact: viewport only"))
        #expect(initial.text.contains("Product 1") && !initial.text.contains("Product 800"))
        let results = provider.results
        try #require(results.count == 2)
        #expect(results[0].joinedText.contains("Product 800") && results[0].joinedText.contains("offscreen"))
        #expect(results[1].joinedText.contains("Product 100"))
        #expect(!results[1].joinedText.contains("compact: viewport only"))

        let mode: PageSnapshot.Mode = provider.capabilities.prefersCompactSnapshots ? .compact : .full
        var before: [Duration] = [], after: [Duration] = []
        let clock = ContinuousClock()
        for index in 0..<5 {
            for compact in [index.isMultiple(of: 2), !index.isMultiple(of: 2)] {
                let start = clock.now
                _ = try await engine.observer.snapshot(mode: compact ? mode : .full, textOnly: compact)
                let elapsed = clock.now - start
                if compact { after.append(elapsed) } else { before.append(elapsed) }
            }
        }
        let oldBytes = results[1].joinedText.utf8.count
        let newBytes = initial.text.utf8.count - AgentSession.initialPagePrefix.utf8.count
        #expect(newBytes < oldBytes / 4)
        print("Oak observation benchmark (800 buttons): full \(before.sorted()[2]), \(oldBytes) bytes; PCC default \(after.sorted()[2]), \(newBytes) bytes")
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

/// A light live check on Private Cloud Compute (#9). Opt-in, so routine test runs don't call
/// the model: `TEST_RUNNER_OAK_APPLE_LIVE=1 xcodebuild test …`. Runs only where the model is available.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OAK_APPLE_LIVE"] == "1"
                              && AppleProvider.availability() == .available))
struct AppleLiveTests {
    @Test func subscribeTaskOnAppleAlone() async throws {
        let s = SettingsStore(defaults: UserDefaults(suiteName: "oak-apple-\(UUID().uuidString)")!,
                              keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.primaryModel = .applePrivateCloud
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
        #expect(app.session.activeProvider == .apple)
    }
}
