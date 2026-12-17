import Foundation
import Testing
@testable import Oak

@MainActor
struct OpenAIProviderTests {
    @Test func lunaIsDefaultForNewAndBlankSettings() throws {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        #expect(settings.openAIModel == "gpt-6-luna")
        #expect(OpenAIProvider.suggestions.first == settings.openAIModel)
        let provider = OpenAIProvider(key: "fixture", model: "  ")
        let request = try provider.request(AgentConversation(), tools: [], system: "Oak")
        let body = try JSONValue.parse(try #require(request.httpBody))
        #expect(body["model"] == "gpt-6-luna")
        #expect(provider.capabilities.contextTokens == 1_050_000)
    }

    @Test func streamingAndReplay() async throws {
        let transport = FixtureTransport([.init(body: #"""
        event: response.output_item.done
        data: {"type":"response.output_item.done","item":{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"ciphertext"}}
        data: {"type":"response.function_call_arguments.delta","delta":"{"}
        data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_1","name":"find","arguments":"{\"name\":\"Cart\"}"}}
        data: {"type":"response.completed","response":{"usage":{"input_tokens":42,"output_tokens":8,"input_tokens_details":{"cached_tokens":12}}}}
        """#), .init(body: #"""
        data: {"type":"response.output_text.delta","delta":"Found it."}
        data: {"type":"response.completed","response":{}}
        """#)])
        let provider = OpenAIProvider(key: "test-key", model: " custom ", transport: transport)
        var conversation = AgentConversation()
        conversation.appendUser("Where is my cart?")
        let tools = [BrowserTools.find.spec]
        var events: [ProviderEvent] = []
        for try await event in provider.respond(to: conversation, tools: tools, system: "Oak") { events.append(event) }
        guard case .opaque(let reasoning) = events.first else { Issue.record("Missing reasoning"); return }
        let call = ToolCall(id: "call_1", name: "find", input: ["name": "Cart"])
        #expect(events == [.opaque(reasoning), .toolCall(call),
                           .usage(TokenUsage(inputTokens: 42, outputTokens: 8, cacheReadInputTokens: 12)), .turnEnded(.toolUse)])
        conversation.append(AgentMessage(role: .assistant, content: [.opaque(reasoning), .toolCall(call)]))
        let result = ToolResult(callID: call.id, content: [.text("Cart"), .image(Data([1, 2]))])
        conversation.append(AgentMessage(role: .user, content: [.toolResult(result)]))
        events.removeAll()
        for try await event in provider.respond(to: conversation, tools: tools, system: "Oak") { events.append(event) }
        #expect(events == [.textDelta("Found it."), .usage(TokenUsage()), .turnEnded(.endTurn)])
        let request = try #require(transport.requests.last)
        #expect(request.timeoutInterval == 600)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        let body = try JSONValue.parse(try #require(request.httpBody))
        #expect(!body.jsonString.contains("test-key"))
        #expect(body["store"] == false)
        #expect(body["model"] == "custom")
        #expect(body["tools"]?[0]?["parameters"] == tools[0].inputSchema.jsonValue)
        let input = try #require(body["input"]?.arrayValue)
        #expect(input.count == 4)
        #expect(input[1]["encrypted_content"] == "ciphertext")
        #expect(input[2]["call_id"] == input[3]["call_id"])
        #expect(input[3]["output"]?[1]?["image_url"] == "data:image/png;base64,AQI=")
    }

    @Test func rejectsInterruptedMalformedAndRefusedTurns() async {
        for body in [
            #"data: {"type":"response.output_text.delta","delta":"partial"}"#,
            #"data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"a","name":"click","arguments":"["}}"#,
            #"data: {"type":"response.failed","response":{"error":{"message":"sensitive"}}}"#,
            "data: {\"type\":\"response.refusal.done\"}\ndata: {\"type\":\"response.completed\",\"response\":{}}"
        ] {
            let provider = OpenAIProvider(key: "test", model: "", transport: FixtureTransport([.init(body: body)]))
            let error = await provider.testConnection()
            #expect(error != nil && error?.contains("sensitive") == false)
        }
    }

    @Test func mapsHTTPFailuresWithoutEchoingResponseBodies() async {
        let transport = FixtureTransport([
            .init(status: 401, body: "sensitive"),
            .init(status: 429, headers: ["retry-after": "61"], body: "sensitive")
        ])
        let provider = OpenAIProvider(key: "test", model: "", transport: transport)
        #expect(provider.model == OpenAIProvider.defaultModel)
        let message = await provider.testConnection()
        #expect(message != nil && message?.contains("sensitive") == false)
        do {
            for try await _ in provider.respond(to: AgentConversation(), tools: [], system: "Oak") {}
            Issue.record("Expected rate limit")
        } catch {
            #expect(error as? ProviderError == .rateLimited(retryAfter: 61))
        }
    }

    @Test func connectionCheckDoesNotWaitForRetries() async {
        let transport = FixtureTransport([.init(status: 429, headers: ["Retry-After": "60"], body: "")])
        let provider = OpenAIProvider(key: "test", model: "", transport: transport, sleep: { _ in
            Issue.record("A connection check should not back off")
        })
        #expect(await provider.testConnection() != nil)
        #expect(transport.requests.count == 1)
        #expect(transport.requests.first?.timeoutInterval == 30)
    }

    @Test func retriesBeforeStreamingOnly() async throws {
        let transport = FixtureTransport([
            .init(status: 429, headers: ["retry-after": "3"], body: ""),
            .init(status: 503, body: ""),
            .init(body: #"""
            data: {"type":"response.output_text.delta","delta":"OK"}
            data: {"type":"response.completed","response":{}}
            """#)
        ])
        let provider = OpenAIProvider(key: "test", model: "", transport: transport, sleep: { delay in
            if transport.requests.count == 1 { #expect(delay == 3) }
            else { #expect((2...2.5).contains(delay)) }
        })
        for try await _ in provider.respond(to: AgentConversation(), tools: [], system: "Oak") {}
        #expect(transport.requests.count == 3)
        let busy = FixtureTransport(Array(repeating: .init(status: 500, body: ""), count: 4))
        let failed = OpenAIProvider(key: "test", model: "", transport: busy, sleep: { _ in })
        do {
            for try await _ in failed.respond(to: AgentConversation(), tools: [], system: "Oak") {}
            Issue.record("Expected retry exhaustion")
        } catch {
            #expect(error as? ProviderError == .server(status: 500, message: "OpenAI is unavailable."))
        }
        #expect(busy.requests.count == 3)
    }

    @Test func incompleteAndOverflow() async throws {
        let transport = FixtureTransport([
            .init(body: #"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#),
            .init(body: #"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}"#),
            .init(status: 400, body: #"{"error":{"code":"context_length_exceeded","message":"private"}}"#),
            .init(body: #"data: {"type":"response.failed","response":{"error":{"code":"context_length_exceeded"}}}"#)
        ])
        let provider = OpenAIProvider(key: "test", model: "", transport: transport)
        var events: [ProviderEvent] = []
        for try await event in provider.respond(to: AgentConversation(), tools: [], system: "Oak") { events.append(event) }
        #expect(events.last == .turnEnded(.maxTokens))
        for expected in [ProviderError.refusal(category: nil), .contextOverflow, .contextOverflow] {
            do {
                for try await _ in provider.respond(to: AgentConversation(), tools: [], system: "Oak") {}
                Issue.record("Expected provider error")
            } catch { #expect(error as? ProviderError == expected) }
        }
        #expect(transport.requests.count == 4)
    }

    @Test func independentCredentialsAndRouting() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let keychain = KeychainStore(service: UUID().uuidString)
        let settings = SettingsStore(defaults: defaults, keychain: keychain)
        defer { settings.setClaudeAPIKey(nil); settings.setOpenAIAPIKey(nil) }
        settings.primaryModel = .openAI
        settings.setClaudeAPIKey("claude-test")
        #expect(await ModelRouter(settings: settings).provider().provider == nil)
        settings.openAIModel = "custom"
        settings.setOpenAIAPIKey(" openai-test ")
        let restored = SettingsStore(defaults: defaults, keychain: keychain)
        #expect(restored.openAIAPIKey == "openai-test")
        #expect(restored.openAIProvider?.model == "custom")
        #expect(await ModelRouter(settings: restored).provider().provider?.id == .openAI)
        #expect(!defaults.dictionaryRepresentation().description.contains("openai-test"))
        restored.setOpenAIAPIKey(nil)
        #expect(restored.claudeAPIKey == "claude-test")
    }
}
