import Foundation

/// Stateless Responses API. Oak owns the redacted history, including encrypted reasoning items.
nonisolated struct OpenAIProvider: AgentModelProvider {
    static let defaultModel = "gpt-6-luna"
    static let suggestions = [defaultModel, "gpt-5.4-mini", "gpt-5.4", "gpt-4.1"]
    let id = ProviderID.openAI
    var capabilities: ProviderCapabilities {
        ProviderCapabilities(supportsImages: true, contextTokens: model == Self.defaultModel ? 1_050_000 : 400_000,
                             supportsEffort: false)
    }
    let model: String
    private let key: String
    private let transport: any HTTPTransport

    private var isConnectionTest = false
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(key: String, model: String, transport: any HTTPTransport = URLSessionTransport(),
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.key = key
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = name.isEmpty ? Self.defaultModel : name
        self.transport = transport
        self.sleep = sleep
    }

    func isAvailable() async -> Availability {
        key.isEmpty ? .unavailable(reason: String(localized: "Add an OpenAI API key in Settings.")) : .available
    }

    func testConnection() async -> String? {
        var conversation = AgentConversation()
        conversation.appendUser("Reply with OK.")
        do {
            var probe = self
            probe.isConnectionTest = true
            for try await _ in probe.respond(to: conversation, tools: [], system: "Be concise.") {}
            return nil
        } catch { return error.localizedDescription }
    }

    private static func image(_ png: Data) -> JSONValue {
        ["type": "input_image", "image_url": .string("data:image/png;base64," + png.base64EncodedString())]
    }

    func request(_ conversation: AgentConversation, tools: [ToolSpec], system: String) throws -> URLRequest {
        guard !key.isEmpty else { throw ProviderError.authentication("Missing OpenAI API key.") }
        var input: [JSONValue] = []
        for message in conversation.messages {
            for block in message.content {
                switch block {
                case .text(let text):
                    input.append(["role": .string(message.role.rawValue), "content": .string(text)])
                case .image(let png):
                    input.append(["role": "user", "content": .array([Self.image(png)])])
                case .toolCall(let call):
                    input.append(["type": "function_call", "call_id": .string(call.id),
                                  "name": .string(call.name), "arguments": .string(call.input.jsonString)])
                case .toolResult(let result):
                    var output: [JSONValue] = []
                    if result.isError { output.append(["type": "input_text", "text": "Tool error:"]) }
                    for item in result.content {
                        switch item {
                        case .text(let text): output.append(["type": "input_text", "text": .string(text)])
                        case .image(let png): output.append(Self.image(png))
                        }
                    }
                    input.append(["type": "function_call_output", "call_id": .string(result.callID),
                                  "output": .array(output)])
                case .opaque(let item):
                    if item.provider == "openai", item.kind == "reasoning" {
                        input.append(try JSONValue.parse(item.payload))
                    }
                }
            }
        }
        let body: JSONValue = [
            "model": .string(model), "stream": true, "store": false, "include": ["reasoning.encrypted_content"],
            "instructions": .string(system.replacingOccurrences(of: ClaudeRequestBuilder.systemSectionBreak, with: "\n\n")),
            "input": .array(input),
            "tools": .array(tools.map { ["type": "function", "name": .string($0.name),
                "description": .string($0.description), "parameters": $0.inputSchema.jsonValue, "strict": false] })
        ]
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = isConnectionTest ? 30 : 600
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try body.jsonData()
        return request
    }

    /// Only retry rejected HTTP requests. Never replay a turn once streaming has begun.
    private func openStream(_ request: URLRequest) async throws -> StreamedResponse {
        var retries = 0
        while true {
            try Task.checkCancellation()
            let response = try await transport.send(request)
            switch response.status {
            case 200: return response
            case 401, 403: throw ProviderError.authentication("Check OpenAI key and model access.")
            case 429, 500...599:
                let retryAfter = response.header("Retry-After").flatMap(Double.init).flatMap {
                    $0.isFinite && $0 >= 0 ? $0 : nil
                }
                guard !isConnectionTest, retries < 2, (retryAfter ?? 0) <= 60 else {
                    if response.status == 429 { throw ProviderError.rateLimited(retryAfter: retryAfter) }
                    throw ProviderError.server(status: response.status, message: "OpenAI is unavailable.")
                }
                let delay = retryAfter ?? (pow(2.0, Double(retries)) + Double.random(in: 0...0.5))
                retries += 1
                try await sleep(delay)
            case 400:
                // Inspect only the error code. The message may echo private request data.
                var body = ""
                for try await line in response.lines {
                    guard body.utf8.count + line.utf8.count <= 16_384 else { break }
                    body += line
                }
                if let json = try? JSONValue.parse(body), json["error"]?["code"] == "context_length_exceeded" {
                    throw ProviderError.contextOverflow
                }
                fallthrough
            default:
                throw ProviderError.badRequest("OpenAI rejected the request. Check the model and its supported inputs.")
            }
        }
    }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do {
                    let response = try await openStream(request(conversation, tools: tools, system: system))
                    var parser = OpenAIStream()
                    for try await line in response.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let events = try parser.consume(String(line.dropFirst(5)))
                        for event in events { stream.yield(event) }
                        if case .turnEnded? = events.last { stream.finish(); return }
                    }
                    throw ProviderError.invalidResponse("OpenAI stream ended early.")
                } catch let error as ProviderError {
                    stream.finish(throwing: error)
                } catch {
                    stream.finish(throwing: Task.isCancelled ? ProviderError.cancelled : ProviderError.network("OpenAI connection interrupted."))
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
}

nonisolated private struct OpenAIStream {
    private var calls = Set<String>()
    private var refused = false
    private var hasText = false

    mutating func consume(_ data: String) throws -> [ProviderEvent] {
        let invalid = ProviderError.invalidResponse("Malformed OpenAI response.")
        guard let event = try? JSONValue.parse(data), let type = event["type"]?.stringValue else { throw invalid }
        switch type {
        case "response.output_text.delta":
            guard let delta = event["delta"]?.stringValue else { throw invalid }
            hasText = hasText || !delta.isEmpty
            return [.textDelta(delta)]
        case "response.refusal.delta", "response.refusal.done":
            refused = true
        case "response.output_item.done":
            guard let item = event["item"] else { throw invalid }
            switch item["type"]?.stringValue {
            case "function_call":
                guard let id = item["call_id"]?.stringValue, !id.isEmpty, calls.insert(id).inserted,
                      let name = item["name"]?.stringValue, !name.isEmpty,
                      let args = item["arguments"]?.stringValue, let input = try? JSONValue.parse(args),
                      input.objectValue != nil else { throw invalid }
                return [.toolCall(ToolCall(id: id, name: name, input: input))]
            case "reasoning":
                if item["encrypted_content"]?.stringValue != nil {
                    return [.opaque(OpaqueBlock(provider: "openai", kind: "reasoning", payload: try item.jsonData()))]
                }
            default: break
            }
        case "response.completed", "response.incomplete":
            guard let response = event["response"] else { throw invalid }
            let usage = response["usage"]
            let tokens = TokenUsage(inputTokens: usage?["input_tokens"]?.intValue ?? 0,
                                    outputTokens: usage?["output_tokens"]?.intValue ?? 0,
                                    cacheReadInputTokens: usage?["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0)
            if response["incomplete_details"]?["reason"] == "content_filter" { refused = true }
            if refused { throw ProviderError.refusal(category: nil) }
            if type == "response.incomplete" {
                guard calls.isEmpty else { throw invalid }
                return [.usage(tokens), .turnEnded(.maxTokens)]
            }
            guard hasText || !calls.isEmpty else { throw invalid }
            return [.usage(tokens), .turnEnded(calls.isEmpty ? .endTurn : .toolUse)]
        case "response.failed", "error":
            switch event["response"]?["error"]?["code"] ?? event["code"] {
            case "context_length_exceeded": throw ProviderError.contextOverflow
            case "rate_limit_exceeded": throw ProviderError.rateLimited(retryAfter: nil)
            default: throw ProviderError.invalidResponse("OpenAI could not complete this request.")
            }
        default: break
        }
        return []
    }
}
