import Foundation

/// A provider-neutral transcript of one agent task, as sent to the model.
///
/// Providers convert it to their wire format. Blocks a provider needs back verbatim
/// (Claude `thinking` blocks with their signatures) are stored as `OpaqueBlock`s and
/// must be re-sent unchanged; other providers skip opaque blocks they don't own.
nonisolated struct AgentConversation: Sendable, Hashable, Codable {
    var messages: [AgentMessage]

    init(messages: [AgentMessage] = []) {
        self.messages = messages
    }

    mutating func append(_ message: AgentMessage) {
        messages.append(message)
    }

    mutating func appendUser(_ text: String) {
        messages.append(AgentMessage(role: .user, content: [.text(text)]))
    }
}

nonisolated struct AgentMessage: Sendable, Hashable, Codable, Identifiable {
    enum Role: String, Sendable, Hashable, Codable {
        case user
        case assistant
        /// An app-level instruction added mid-task ("the user switched to Claude",
        /// "budget nearly exhausted"). Never page-derived (#15).
        case system
    }

    var id: UUID
    var role: Role
    var content: [ContentBlock]

    init(id: UUID = UUID(), role: Role, content: [ContentBlock]) {
        self.id = id
        self.role = role
        self.content = content
    }

    var toolCalls: [ToolCall] { content.compactMap { if case .toolCall(let c) = $0 { c } else { nil } } }
    var toolResults: [ToolResult] { content.compactMap { if case .toolResult(let r) = $0 { r } else { nil } } }
    var text: String { content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() }
}

nonisolated enum ContentBlock: Sendable, Hashable, Codable {
    case text(String)
    /// PNG image data attached directly to a message (outside a tool result).
    case image(Data)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    case opaque(OpaqueBlock)
}

/// A provider-specific block that must round-trip unchanged.
nonisolated struct OpaqueBlock: Sendable, Hashable, Codable {
    /// The provider that produced it, e.g. `"claude"`. Other providers skip it.
    var provider: String
    /// The block's type on the wire, e.g. `"thinking"` or `"redacted_thinking"`.
    var kind: String
    /// The block's exact JSON bytes as they must be sent back.
    var payload: Data
}
