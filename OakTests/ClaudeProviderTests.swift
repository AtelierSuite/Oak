import Foundation
import Synchronization
import Testing
@testable import Oak

/// Replays recorded SSE fixtures; records requests. No network.
final class FixtureTransport: HTTPTransport, Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body: String
    }

    private let state: Mutex<(replies: [Reply], requests: [URLRequest])>

    init(_ replies: [Reply]) {
        state = Mutex((replies, []))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func send(_ request: URLRequest) async throws -> StreamedResponse {
        let reply: Reply = state.withLock { s in
            s.requests.append(request)
            return s.replies.isEmpty ? Reply(status: 500, body: "{\"type\":\"error\",\"error\":{\"message\":\"no fixture\"}}") : s.replies.removeFirst()
        }
        let lines = AsyncThrowingStream<String, Error> { c in
            for line in reply.body.components(separatedBy: "\n") { c.yield(line) }
            c.finish()
        }
        return StreamedResponse(status: reply.status, headers: reply.headers, lines: lines)
    }

    static func fixture(_ name: String) throws -> Reply {
        let url = try #require(Bundle(for: FixtureBundleToken.self).url(forResource: name, withExtension: "sse"))
        return Reply(body: try String(contentsOf: url, encoding: .utf8))
    }
}

final class CapturingLog: ProviderLogSink, Sendable {
    private let lines = Mutex<[String]>([])
    func log(_ line: String) { lines.withLock { $0.append(line) } }
    var all: String { lines.withLock { $0.joined(separator: "\n") } }
}

struct ClaudeProviderTests {
    static let key = "sk-ant-test-SECRET-KEY-1234567890abcd"

    func provider(_ transport: FixtureTransport, log: CapturingLog = CapturingLog(), model: String = "claude-opus-5-5") -> ClaudeProvider {
        var config = ClaudeConfig()
        config.apiKey = Self.key
        config.model = model
        return ClaudeProvider(config: config, transport: transport, log: log, backoff: { _, _ in 0.01 })
    }

    func collect(_ p: ClaudeProvider, _ conversation: AgentConversation, tools: [ToolSpec] = [],
                 system: String = "You are Oak.") async throws -> [ProviderEvent] {
        var events: [ProviderEvent] = []
        for try await e in p.respond(to: conversation, tools: tools, system: system) { events.append(e) }
        return events
    }

    func body(_ request: URLRequest) throws -> JSONValue {
        try JSONValue.parse(try #require(request.httpBody))
    }

    var hello: AgentConversation {
        var c = AgentConversation()
        c.appendUser("What is the capital of France?")
        return c
    }

    // MARK: Fixtures

    @Test func textOnlyReply() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("text-only")])
        let events = try await collect(provider(t), hello)
        let text = events.compactMap { if case .textDelta(let d) = $0 { d } else { nil } }.joined()
        #expect(text == "The capital of France is **Paris**.")
        #expect(events.last == .turnEnded(.endTurn))
        #expect(events.contains(.usage(TokenUsage(inputTokens: 1200, outputTokens: 12, cacheReadInputTokens: 0, cacheCreationInputTokens: 1100))))
    }

    @Test func parallelToolCalls() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("parallel-tools")])
        let events = try await collect(provider(t), hello, tools: BrowserToolsSpecs.sample)
        let calls = events.compactMap { if case .toolCall(let c) = $0 { c } else { nil } }
        #expect(calls == [ToolCall(id: "toolu_A", name: "snapshot", input: ["mode": "full"]),
                          ToolCall(id: "toolu_B", name: "read_text", input: [:])])
        #expect(events.last == .turnEnded(.toolUse))
    }

    @Test func thinkingAndToolCallRoundTripByteIdentical() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("thinking-tool"), try FixtureTransport.fixture("text-only")])
        let p = provider(t)
        let events = try await collect(p, hello, tools: BrowserToolsSpecs.sample)

        // Rebuild the assistant message as AgentSession does (event order = block order).
        var blocks: [ContentBlock] = []
        for e in events {
            switch e {
            case .opaque(let o): blocks.append(.opaque(o))
            case .toolCall(let c): blocks.append(.toolCall(c))
            case .textDelta(let d): blocks.append(.text(d))
            default: break
            }
        }
        let summaries = events.compactMap { if case .thinkingSummary(let s) = $0 { s } else { nil } }.joined()
        #expect(summaries.hasPrefix("Opening the site first"))
        let opaque = blocks.compactMap { if case .opaque(let o) = $0 { o } else { nil } }
        #expect(opaque.map(\.kind) == ["thinking", "redacted_thinking"])
        let call = try #require(blocks.compactMap { if case .toolCall(let c) = $0 { c } else { nil } }.first)
        #expect(call.input == ["url": "https://example.com/search?q=café"], "tool input parsed with a JSON decoder")

        var conversation = hello
        conversation.append(AgentMessage(role: .assistant, content: blocks))
        conversation.append(AgentMessage(role: .user, content: [.toolResult(ToolResult(callID: call.id, content: [.text("Loaded")]))]))
        _ = try await collect(p, conversation, tools: BrowserToolsSpecs.sample)

        // The second request carries both thinking blocks byte-for-byte, in order, before tool_use.
        let raw = try #require(t.requests[1].httpBody)
        for block in opaque {
            #expect(raw.range(of: block.payload) != nil, "\(block.kind) block re-sent byte-identical")
        }
        let body = try self.body(t.requests[1])
        let assistant = try #require(body["messages"]?.arrayValue?[1])
        #expect(assistant["role"] == "assistant")
        #expect(assistant["content"]?.arrayValue?.map { $0["type"]?.stringValue ?? "" } == ["thinking", "redacted_thinking", "tool_use"])
        #expect(assistant["content"]?[0]?["signature"] == "EqQBCkYIBxgCKkCsig+/Part1==Part2/xyz")
        #expect(assistant["content"]?[1]?["data"] == "ENCRYPTED+blob/==")
        let results = try #require(body["messages"]?.arrayValue?[2])
        #expect(results["content"]?[0]?["type"] == "tool_result")
        #expect(results["content"]?[0]?["tool_use_id"] == "toolu_C")
    }

    @Test func refusalSurfacesTheCategory() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("refusal")])
        await #expect(throws: ProviderError.refusal(category: "cyber")) {
            _ = try await collect(provider(t), hello)
        }
    }

    @Test func retriesOn429HonouringRetryAfterThenSucceeds() async throws {
        let t = FixtureTransport([
            .init(status: 429, headers: ["retry-after": "0"], body: #"{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}"#),
            .init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            try FixtureTransport.fixture("overloaded-midstream"),
            try FixtureTransport.fixture("text-only"),
        ])
        let log = CapturingLog()
        let events = try await collect(provider(t, log: log), hello)
        #expect(t.requests.count == 4)
        #expect(events.last == .turnEnded(.endTurn))
        #expect(log.all.contains("retrying"))
    }

    @Test func givesUpAfterThreeRetries() async throws {
        let busy = FixtureTransport.Reply(status: 503, body: #"{"type":"error","error":{"type":"api_error","message":"down"}}"#)
        let t = FixtureTransport([busy, busy, busy, busy, busy])
        await #expect(throws: ProviderError.server(status: 503, message: "down")) { _ = try await collect(provider(t), hello) }
        #expect(t.requests.count == 4, "1 attempt + 3 retries")
    }

    @Test func badRequestShowsTheAPIMessageVerbatimAndAuthErrorsPointAtTheKey() async throws {
        let t = FixtureTransport([.init(status: 400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"model: claude-nope does not exist"}}"#)])
        await #expect(throws: ProviderError.badRequest("model: claude-nope does not exist")) { _ = try await collect(provider(t), hello) }
        let auth = FixtureTransport([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        do {
            _ = try await collect(provider(auth), hello)
            Issue.record("expected an error")
        } catch let e as ProviderError {
            #expect(e.errorDescription?.contains("API key") == true)
        }
    }

    @Test func midStreamFallbackDropsTheDeclinedAttemptsToolCalls() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("fallback-midstream"), try FixtureTransport.fixture("text-only")])
        let p = provider(t)
        let events = try await collect(p, hello, tools: BrowserToolsSpecs.sample)
        let calls = events.compactMap { if case .toolCall(let c) = $0 { c.id } else { nil } }
        #expect(calls == ["toolu_after"], "the click from the declined attempt must not run")
        var blocks: [ContentBlock] = []
        for e in events {
            if case .opaque(let o) = e { blocks.append(.opaque(o)) }
            if case .toolCall(let c) = e { blocks.append(.toolCall(c)) }
        }
        var conversation = hello
        conversation.append(AgentMessage(role: .assistant, content: blocks))
        conversation.append(AgentMessage(role: .user, content: [.toolResult(ToolResult(callID: "toolu_after", content: [.text("ok")]))]))
        _ = try await collect(p, conversation, tools: BrowserToolsSpecs.sample)
        let assistant = try #require(try body(t.requests[1])["messages"]?[1])
        // Thinking before the boundary is omitted; the fallback block stays in place.
        #expect(assistant["content"]?.arrayValue?.map { $0["type"]?.stringValue ?? "" } == ["fallback", "tool_use"])
    }

    // MARK: Request shape

    @Test func requestShapeFollowsTheAPIRules() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("text-only")])
        var conversation = hello
        conversation.append(AgentMessage(role: .assistant, content: [.text("Thinking about it.")]))
        conversation.appendUser("Go on")
        conversation.append(AgentMessage(role: .system, content: [.text("Budget nearly exhausted.")]))
        _ = try await collect(provider(t), conversation, tools: BrowserToolsSpecs.sample,
                              system: "Main prompt" + ClaudeRequestBuilder.systemSectionBreak + "Skills index")
        let request = try #require(t.requests.first)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == Self.key)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta")?.contains("context-management-2025-06-27") == true)

        let b = try body(request)
        #expect(b["model"] == "claude-opus-5-5")
        #expect(b["stream"] == true)
        #expect(b["max_tokens"] == 32000)
        #expect(b["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(b["output_config"] == ["effort": "medium"])
        #expect(b["tool_choice"] == ["type": "auto"])
        for banned in ["temperature", "top_p", "top_k"] { #expect(b[banned] == nil) }
        #expect(b["thinking"]?["budget_tokens"] == nil)
        #expect(b["fallbacks"] == "default")

        let system = try #require(b["system"]?.arrayValue)
        #expect(system.map { $0["text"]?.stringValue } == ["Main prompt", "Skills index"])
        #expect(system[0]["cache_control"] == nil)
        #expect(system[1]["cache_control"] == ["type": "ephemeral"])

        let tool = try #require(b["tools"]?.arrayValue?.first)
        #expect(tool["strict"] == true)
        #expect(tool["input_schema"]?["additionalProperties"] == false)
        #expect(tool["input_schema"]?["properties"]?["timeout_s"]?["maximum"] == nil, "numeric bounds moved to the description")

        let messages = try #require(b["messages"]?.arrayValue)
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["user", "assistant", "user", "system"])
        #expect(messages[2]["content"]?.arrayValue?.last?["cache_control"] == ["type": "ephemeral"], "breakpoint on the last message")
        #expect(b["context_management"]?["edits"]?[0]?["type"] == "clear_tool_uses_20250919")
    }

    @Test func modelsWithoutSystemMessagesGetAnAppNoteAndNoFallbacks() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("text-only")])
        var conversation = hello
        conversation.append(AgentMessage(role: .system, content: [.text("Wrap up.")]))
        _ = try await collect(provider(t, model: "claude-sonnet-5"), conversation)
        let b = try body(try #require(t.requests.first))
        let messages = try #require(b["messages"]?.arrayValue)
        #expect(messages.count == 1, "merged into the user turn")
        #expect(messages[0]["content"]?.arrayValue?.last?["text"] == "[Oak app instruction] Wrap up.")
        #expect(b["fallbacks"] == nil)
    }

    @Test func strictToolsCappedAtAPILimit() async throws {
        let t = FixtureTransport([try FixtureTransport.fixture("text-only")])
        var specs: [ToolSpec] = (0..<5).map {
            ToolSpec(name: "empty_\($0)", description: "No args", inputSchema: .empty, requiresPageLock: false)
        }
        specs += (0..<20).map {
            ToolSpec(name: "param_\($0)", description: "Has arg", inputSchema: .object(properties: [
                .init("x", .string()),
            ]), requiresPageLock: false)
        }
        _ = try await collect(provider(t), hello, tools: specs)
        let b = try body(try #require(t.requests.first))
        let tools = try #require(b["tools"]?.arrayValue)
        #expect(tools.count == 25)
        let strictNames = tools.filter { $0["strict"] == true }.compactMap { $0["name"]?.stringValue }
        #expect(strictNames.count == ClaudeRequestBuilder.maxStrictTools)
        #expect(strictNames.allSatisfy { $0.hasPrefix("param_") })
    }

    @Test func availabilityNeedsAKey() async {
        var config = ClaudeConfig()
        #expect(await ClaudeProvider(config: config).isAvailable() != .available)
        config.apiKey = "sk-ant-x"
        #expect(await ClaudeProvider(config: config).isAvailable() == .available)
    }

    @Test func apiKeyNeverAppearsInLogs() async throws {
        let log = CapturingLog()
        let t = FixtureTransport([
            .init(status: 429, headers: ["retry-after": "0"], body: "{}"),
            try FixtureTransport.fixture("thinking-tool"),
            .init(status: 401, body: #"{"type":"error","error":{"message":"bad key"}}"#),
        ])
        let p = provider(t, log: log)
        _ = try await collect(p, hello, tools: BrowserToolsSpecs.sample)
        _ = try? await collect(p, hello)
        #expect(!log.all.isEmpty)
        #expect(!log.all.contains(Self.key))
        #expect(!log.all.contains("SECRET-KEY"))
    }
}

/// A few tool specs for request-shape tests.
enum BrowserToolsSpecs {
    static let sample: [ToolSpec] = [
        ToolSpec(name: "wait_for", description: "Wait", inputSchema: .object(properties: [
            .init("timeout_s", .integer(minimum: 1, maximum: 60), required: false),
        ]), requiresPageLock: false),
        ToolSpec(name: "snapshot", description: "Snapshot", inputSchema: .object(properties: [
            .init("mode", .string(description: nil, enumValues: ["compact", "full"]), required: false),
        ]), requiresPageLock: false),
    ]
}
