import Foundation

/// Turns Messages API SSE `data:` payloads into `ProviderEvent`s (#8).
///
/// Handles `message_start`, `content_block_start/delta/stop` (`text_delta`, `thinking_delta`,
/// `signature_delta`, `input_json_delta`), `message_delta`, `message_stop`, `ping` and `error`.
/// Thinking blocks are re-serialized as opaque blocks to send back unchanged. Tool calls are
/// held until the message ends: after a mid-stream server-side fallback, calls made before the
/// `fallback` block belong to the declined attempt and must not run.
nonisolated struct ClaudeStreamParser {
    enum Outcome: Equatable {
        case events([ProviderEvent])
        case finished
    }

    struct StreamError: Error, Equatable {
        let type: String
        let message: String
    }

    private enum Block {
        case text
        case thinking(text: String, signature: String)
        case toolUse(id: String, name: String, json: String)
        case passthrough(JSONValue)
    }

    private var blocks: [Int: Block] = [:]
    private var pendingCalls: [ToolCall] = []
    private(set) var stopReason: StopReason?
    private(set) var stopCategory: String?
    private(set) var usage = TokenUsage()
    private(set) var model: String?
    /// True once any content has been emitted (a retry is no longer safe).
    private(set) var emittedContent = false
    private(set) var appliedContextEdits: [JSONValue] = []

    /// Feeds one SSE line. Returns events to yield, or `.finished` at `message_stop`.
    mutating func consume(line: String) throws -> Outcome {
        guard line.hasPrefix("data:") else { return .events([]) } // `event:` lines and blanks
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, let json = try? JSONValue.parse(payload) else { return .events([]) }
        return try consume(json)
    }

    mutating func consume(_ json: JSONValue) throws -> Outcome {
        switch json["type"]?.stringValue {
        case "message_start":
            let m = json["message"]
            model = m?["model"]?.stringValue
            if let u = m?["usage"] { usage = Self.usage(u) }
            return .events([])

        case "content_block_start":
            guard let index = json["index"]?.intValue, let block = json["content_block"] else { return .events([]) }
            switch block["type"]?.stringValue {
            case "text":
                blocks[index] = .text
                let initial = block["text"]?.stringValue ?? ""
                if !initial.isEmpty { emittedContent = true; return .events([.textDelta(initial)]) }
            case "thinking":
                blocks[index] = .thinking(text: block["thinking"]?.stringValue ?? "", signature: block["signature"]?.stringValue ?? "")
            case "tool_use":
                blocks[index] = .toolUse(id: block["id"]?.stringValue ?? "", name: block["name"]?.stringValue ?? "", json: "")
            case "fallback":
                // A mid-output fallback boundary: the declined attempt's tool calls are void.
                pendingCalls.removeAll()
                blocks[index] = .passthrough(block)
            default:
                // redacted_thinking and any block type we don't know: keep verbatim.
                blocks[index] = .passthrough(block)
            }
            return .events([])

        case "content_block_delta":
            guard let index = json["index"]?.intValue, let delta = json["delta"] else { return .events([]) }
            switch (blocks[index], delta["type"]?.stringValue) {
            case (.text, "text_delta"):
                let t = delta["text"]?.stringValue ?? ""
                emittedContent = true
                return .events(t.isEmpty ? [] : [.textDelta(t)])
            case (.thinking(let text, let sig), "thinking_delta"):
                let t = delta["thinking"]?.stringValue ?? ""
                blocks[index] = .thinking(text: text + t, signature: sig)
                return .events(t.isEmpty ? [] : [.thinkingSummary(t)])
            case (.thinking(let text, let sig), "signature_delta"):
                blocks[index] = .thinking(text: text, signature: sig + (delta["signature"]?.stringValue ?? ""))
            case (.toolUse(let id, let name, let partial), "input_json_delta"):
                blocks[index] = .toolUse(id: id, name: name, json: partial + (delta["partial_json"]?.stringValue ?? ""))
            default:
                break
            }
            return .events([])

        case "content_block_stop":
            guard let index = json["index"]?.intValue, let block = blocks.removeValue(forKey: index) else { return .events([]) }
            switch block {
            case .text:
                return .events([])
            case .thinking(let text, let signature):
                emittedContent = true
                let payload = WireJSON.object([("type", .string("thinking")), ("thinking", .string(text)),
                                               ("signature", .string(signature))]).data
                return .events([.opaque(OpaqueBlock(provider: "claude", kind: "thinking", payload: payload))])
            case .toolUse(let id, let name, let partial):
                // Parse with a JSON decoder, never by string matching.
                let input: JSONValue
                if partial.trimmingCharacters(in: .whitespaces).isEmpty {
                    input = .object([:])
                } else if let parsed = try? JSONValue.parse(partial) {
                    input = parsed
                } else {
                    input = .object(["__invalid_json": .string(String(partial.prefix(200)))])
                }
                emittedContent = true
                pendingCalls.append(ToolCall(id: id, name: name, input: input))
                return .events([])
            case .passthrough(let raw):
                emittedContent = true
                let kind = raw["type"]?.stringValue ?? "unknown"
                return .events([.opaque(OpaqueBlock(provider: "claude", kind: kind, payload: (try? raw.jsonData()) ?? Data()))])
            }

        case "message_delta":
            if let reason = json["delta"]?["stop_reason"]?.stringValue { stopReason = Self.stopReason(reason) }
            if let category = json["delta"]?["stop_details"]?["category"]?.stringValue { stopCategory = category }
            if let u = json["usage"] {
                if let out = u["output_tokens"]?.intValue { usage.outputTokens = out }
                if let i = u["input_tokens"]?.intValue, i > 0 { usage.inputTokens = i }
                if let r = u["cache_read_input_tokens"]?.intValue, r > 0 { usage.cacheReadInputTokens = r }
                if let c = u["cache_creation_input_tokens"]?.intValue, c > 0 { usage.cacheCreationInputTokens = c }
            }
            if let edits = json["context_management"]?["applied_edits"]?.arrayValue { appliedContextEdits = edits }
            return .events([])

        case "message_stop":
            var events: [ProviderEvent] = pendingCalls.map(ProviderEvent.toolCall)
            pendingCalls.removeAll()
            events.append(.usage(usage))
            events.append(.turnEnded(stopReason ?? .endTurn))
            return .events(events) // `.finished` follows: the caller ends after yielding these

        case "error":
            let e = json["error"]
            throw StreamError(type: e?["type"]?.stringValue ?? "error", message: e?["message"]?.stringValue ?? "stream error")

        default: // ping and unknown events
            return .events([])
        }
    }

    var isComplete: Bool { stopReason != nil }

    static func stopReason(_ s: String) -> StopReason {
        switch s {
        case "end_turn": .endTurn
        case "tool_use": .toolUse
        case "max_tokens": .maxTokens
        case "pause_turn": .pauseTurn
        case "refusal": .refusal
        case "stop_sequence": .stopSequence
        default: .other
        }
    }

    static func usage(_ u: JSONValue) -> TokenUsage {
        TokenUsage(inputTokens: u["input_tokens"]?.intValue ?? 0,
                   outputTokens: u["output_tokens"]?.intValue ?? 0,
                   cacheReadInputTokens: u["cache_read_input_tokens"]?.intValue ?? 0,
                   cacheCreationInputTokens: u["cache_creation_input_tokens"]?.intValue ?? 0)
    }
}
