import Foundation

/// Claude settings (#14): endpoint and model live in `UserDefaults`; the API key comes from the Keychain.
nonisolated struct ClaudeConfig: Sendable, Equatable {
    static let defaultEndpoint = URL(string: "https://api.anthropic.com")!
    static let defaultModel = "claude-opus-5-5"
    static let suggestedModels = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"]
    static let anthropicVersion = "2026-10-21"

    var endpoint: URL = defaultEndpoint
    var apiKey: String = ""
    var model: String = defaultModel
    var effort: String = "medium"
    var maxTokens: Int = 32_000

    var messagesURL: URL { endpoint.appending(path: "v1/messages") }

    /// Models that accept server-side `fallbacks: "default"` (Haiku has no server-side fallback).
    var supportsServerFallback: Bool {
        endpoint.host() == "api.anthropic.com"
            && ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-2", "claude-fable-5-1"].contains(model)
    }

    /// Models that accept mid-conversation `role: "system"` messages.
    var supportsSystemMessages: Bool {
        let m = model
        return m.hasPrefix("claude-opus-5") || m.hasPrefix("claude-fable-5") || m.hasPrefix("claude-mythos-5")
            || m == "claude-opus-4-8" || m == "claude-sonnet-5-5" || m == "claude-haiku-5-5"
    }
}

/// Builds `POST /v1/messages` requests from the provider-neutral conversation (#8).
nonisolated enum ClaudeRequestBuilder {
    static let contextEditingBeta = "context-management-2025-06-27"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Sections of the system prompt are separated by this character; each becomes a block, and
    /// the last one (the skills index, #12) carries a cache breakpoint.
    static let systemSectionBreak = "\u{1E}"
    /// Tools whose results context editing must never clear.
    static let neverClearTools = ["load_skill", "update_plan", "note"]
    /// Anthropic's Messages API allows at most 20 strict tools per request.
    static let maxStrictTools = 20

    static func request(config: ClaudeConfig, conversation: AgentConversation, tools: [ToolSpec],
                        system: String) -> URLRequest {
        var request = URLRequest(url: config.messagesURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(ClaudeConfig.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("text/event-stream", forHTTPHeaderField: "accept")
        var betas = [contextEditingBeta]
        if config.supportsServerFallback { betas.append(fallbackBeta) }
        request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        request.httpBody = body(config: config, conversation: conversation, tools: tools, system: system).data
        return request
    }

    static func body(config: ClaudeConfig, conversation: AgentConversation, tools: [ToolSpec], system: String) -> WireJSON {
        var fields: [(String, WireJSON)] = [
            ("model", .string(config.model)),
            ("max_tokens", .int(config.maxTokens)),
            ("stream", .bool(true)),
            // Always explicit: the default effort differs per model. No temperature/top_p/top_k,
            // no budget_tokens, no disabled thinking (400s on current models).
            ("thinking", .object([("type", .string("adaptive")), ("display", .string("summarized"))])),
            ("output_config", .object([("effort", .string(config.effort))])),
            ("system", systemBlocks(system)),
        ]
        if !tools.isEmpty {
            fields.append(("tools", toolsJSON(tools)))
            // Forced tool_choice (any/tool) is a 400 on current models; always auto.
            fields.append(("tool_choice", .object([("type", .string("auto"))])))
        }
        fields.append(("messages", messages(conversation, config: config)))
        // Server-side context editing instead of rewriting history, so preserved thinking's
        // history check and the prompt cache stay valid (#7 context hygiene for Claude).
        fields.append(("context_management", .object([("edits", .array([.object([
            ("type", .string("clear_tool_uses_20250919")),
            ("trigger", .object([("type", .string("input_tokens")), ("value", .int(60_000))])),
            ("keep", .object([("type", .string("tool_uses")), ("value", .int(6))])),
            ("clear_at_least", .object([("type", .string("input_tokens")), ("value", .int(10_000))])),
            ("exclude_tools", .array(neverClearTools.map { .string($0) })),
        ])]))])))
        if config.supportsServerFallback {
            fields.append(("fallbacks", .string("default")))
        }
        return .object(fields)
    }

    static func systemBlocks(_ system: String) -> WireJSON {
        let sections = system.components(separatedBy: systemSectionBreak)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let blocks: [WireJSON] = sections.enumerated().map { i, text in
            var b: [(String, WireJSON)] = [("type", .string("text")), ("text", .string(text))]
            // Breakpoint after tools + system (the last system block).
            if i == sections.count - 1 { b.append(("cache_control", .object([("type", .string("ephemeral"))]))) }
            return .object(b)
        }
        return .array(blocks)
    }

    static func toolsJSON(_ tools: [ToolSpec]) -> WireJSON {
        var strictIndices = Set<Int>()
        for (i, spec) in tools.enumerated() where strictIndices.count < maxStrictTools {
            if case .object(let props, _) = spec.inputSchema, !props.isEmpty {
                strictIndices.insert(i)
            }
        }
        for i in tools.indices where strictIndices.count < maxStrictTools {
            strictIndices.insert(i)
        }
        return .array(tools.enumerated().map { i, spec in
            toolJSON(spec, strict: strictIndices.contains(i))
        })
    }

    static func toolJSON(_ spec: ToolSpec, strict: Bool = true) -> WireJSON {
        var fields: [(String, WireJSON)] = [
            ("name", .string(spec.name)),
            ("description", .string(spec.description)),
            ("input_schema", .value(strict ? strictSchema(spec.inputSchema) : spec.inputSchema.jsonValue)),
        ]
        if strict { fields.append(("strict", .bool(true))) }
        return .object(fields)
    }

    /// Strict tool schemas don't take numeric bounds; move them into the description (inputs are
    /// still validated against the full schema before a tool runs).
    static func strictSchema(_ schema: JSONSchema) -> JSONValue {
        func clean(_ v: JSONValue) -> JSONValue {
            guard var o = v.objectValue else { return v }
            var bounds: [String] = []
            if let min = o.removeValue(forKey: "minimum")?.intValue { bounds.append("min \(min)") }
            if let max = o.removeValue(forKey: "maximum")?.intValue { bounds.append("max \(max)") }
            if !bounds.isEmpty {
                let d = o["description"]?.stringValue.map { $0 + " " } ?? ""
                o["description"] = .string(d + "(\(bounds.joined(separator: ", ")))")
            }
            if let props = o["properties"]?.objectValue { o["properties"] = .object(props.mapValues(clean)) }
            if let items = o["items"] { o["items"] = clean(items) }
            return .object(o)
        }
        return clean(schema.jsonValue)
    }

    // MARK: Messages

    static func messages(_ conversation: AgentConversation, config: ClaudeConfig) -> WireJSON {
        // Convert, then merge consecutive same-role messages (all tool results of a turn are one
        // user message; an app note after tool results joins them when system messages aren't
        // supported).
        var out: [(role: String, blocks: [WireJSON])] = []
        for message in conversation.messages {
            var role: String
            var blocks: [WireJSON]
            switch message.role {
            case .user:
                role = "user"
                blocks = message.content.compactMap(userBlock)
            case .assistant:
                role = "assistant"
                blocks = assistantBlocks(message.content)
            case .system:
                if config.supportsSystemMessages {
                    role = "system"
                    blocks = [.object([("type", .string("text")), ("text", .string(message.text))])]
                } else {
                    role = "user"
                    blocks = [.object([("type", .string("text")), ("text", .string("[Oak app instruction] " + message.text))])]
                }
            }
            if blocks.isEmpty { continue }
            if let last = out.last, last.role == role, role != "system" {
                out[out.count - 1].blocks += blocks
            } else {
                out.append((role, blocks))
            }
        }
        // Breakpoint on the last block of the last user/assistant message.
        if let i = out.lastIndex(where: { $0.role != "system" }), case .object(var pairs)? = out[i].blocks.last {
            pairs.append(("cache_control", .object([("type", .string("ephemeral"))])))
            out[i].blocks[out[i].blocks.count - 1] = .object(pairs)
        }
        return .array(out.map { .object([("role", .string($0.role)), ("content", .array($0.blocks))]) })
    }

    private static func userBlock(_ block: ContentBlock) -> WireJSON? {
        switch block {
        case .text(let t): return .object([("type", .string("text")), ("text", .string(t))])
        case .image(let png): return imageJSON(png)
        case .toolResult(let r):
            var content: [WireJSON] = []
            for c in r.content {
                switch c {
                case .text(let t): content.append(.object([("type", .string("text")), ("text", .string(t))]))
                case .image(let png): content.append(imageJSON(png))
                }
            }
            if content.isEmpty { content = [.object([("type", .string("text")), ("text", .string("(no output)"))])] }
            var pairs: [(String, WireJSON)] = [
                ("type", .string("tool_result")), ("tool_use_id", .string(r.callID)), ("content", .array(content)),
            ]
            if r.isError { pairs.append(("is_error", .bool(true))) }
            return .object(pairs)
        case .toolCall, .opaque:
            return nil
        }
    }

    /// Assistant blocks in order. Opaque Claude blocks are sent back byte-for-byte. After a
    /// mid-output server-side fallback, thinking and tool_use blocks before the last `fallback`
    /// block are omitted, and the `fallback` block stays where it was.
    private static func assistantBlocks(_ content: [ContentBlock]) -> [WireJSON] {
        let lastFallback = content.lastIndex { if case .opaque(let o) = $0 { o.provider == "claude" && o.kind == "fallback" } else { false } }
        var out: [WireJSON] = []
        for (i, block) in content.enumerated() {
            let beforeBoundary = lastFallback.map { i < $0 } ?? false
            switch block {
            case .text(let t):
                if !t.isEmpty { out.append(.object([("type", .string("text")), ("text", .string(t))])) }
            case .toolCall(let c):
                if beforeBoundary { continue }
                out.append(.object([("type", .string("tool_use")), ("id", .string(c.id)), ("name", .string(c.name)),
                                    ("input", .value(c.input.objectValue == nil ? .object([:]) : c.input))]))
            case .opaque(let o):
                guard o.provider == "claude" else { continue } // other providers' blocks are skipped
                if beforeBoundary, o.kind == "thinking" || o.kind == "redacted_thinking" { continue }
                out.append(.raw(o.payload))
            case .image, .toolResult:
                continue
            }
        }
        return out
    }

    private static func imageJSON(_ png: Data) -> WireJSON {
        .object([("type", .string("image")), ("source", .object([
            ("type", .string("base64")), ("media_type", .string("image/png")), ("data", .string(png.base64EncodedString())),
        ]))])
    }
}
