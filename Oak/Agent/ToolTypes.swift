import Foundation

/// Describes a tool offered to the model.
nonisolated struct ToolSpec: Sendable, Hashable, Codable {
    let name: String
    let description: String
    let inputSchema: JSONSchema
    /// Tools that act on the page. They are rejected unless the agent holds control (#6),
    /// and they run sequentially, never concurrently.
    let requiresPageLock: Bool

    init(name: String, description: String, inputSchema: JSONSchema, requiresPageLock: Bool) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.requiresPageLock = requiresPageLock
    }

    /// A tool that takes no input.
    init(name: String, description: String, requiresPageLock: Bool) {
        self.init(name: name, description: description, inputSchema: .object(properties: []), requiresPageLock: requiresPageLock)
    }
}

/// A tool call requested by the model.
nonisolated struct ToolCall: Sendable, Hashable, Codable, Identifiable {
    let id: String
    let name: String
    let input: JSONValue
}

/// One piece of tool output.
nonisolated enum ToolContent: Sendable, Hashable, Codable {
    case text(String)
    /// PNG image data.
    case image(Data)

    var text: String? { if case .text(let t) = self { t } else { nil } }
}

/// The output of one tool call.
nonisolated struct ToolResult: Sendable, Hashable, Codable {
    var callID: String
    var content: [ToolContent]
    var isError: Bool
    /// A page action that changed nothing (no URL or DOM change); feeds no-progress detection (#9).
    /// Not sent to models.
    var noEffect = false

    private enum CodingKeys: String, CodingKey { case callID, content, isError }

    init(callID: String, content: [ToolContent], isError: Bool = false) {
        self.callID = callID
        self.content = content
        self.isError = isError
    }

    static func text(_ text: String, callID: String = "", isError: Bool = false) -> ToolResult {
        ToolResult(callID: callID, content: [.text(text)], isError: isError)
    }

    static func error(_ message: String, callID: String = "") -> ToolResult {
        .text(message, callID: callID, isError: true)
    }

    /// All text content joined by newlines.
    var joinedText: String { content.compactMap(\.text).joined(separator: "\n") }
}

/// A tool the agent can call. Implementations live in their own modules and are
/// registered with the `ToolRegistry` (#7).
@MainActor
protocol AgentTool {
    var spec: ToolSpec { get }
    func run(_ input: JSONValue, context: ToolContext) async throws -> ToolResult
}

/// What a tool can reach while it runs.
@MainActor
final class ToolContext {
    let callID: String
    weak var app: AppModel?

    init(callID: String, app: AppModel?) {
        self.callID = callID
        self.app = app
    }
}
