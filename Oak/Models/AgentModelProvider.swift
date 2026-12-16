import Foundation

/// Identifies a model provider.
nonisolated enum ProviderID: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Apple Private Cloud Compute.
    case apple
    case claude, openAI
    /// Scripted providers used by tests and fixtures.
    case mock(String)

    var description: String {
        switch self {
        case .apple: "Apple Private Cloud Compute"
        case .claude: "Claude"
        case .openAI: "OpenAI"
        case .mock(let name): "Mock (\(name))"
        }
    }

    var isApple: Bool { if case .apple = self { true } else { false } }
}

nonisolated struct ProviderCapabilities: Sendable, Hashable {
    var supportsImages: Bool
    var contextTokens: Int
    var supportsEffort: Bool
    /// Whether the provider prefers compact page snapshots (small context windows).
    var prefersCompactSnapshots: Bool
    /// The provider trims old tool results itself (Claude server-side context editing), so the
    /// session must not rewrite history: preserved thinking rejects edited prefixes (#8).
    var managesContextServerSide: Bool

    init(supportsImages: Bool, contextTokens: Int, supportsEffort: Bool, prefersCompactSnapshots: Bool = false,
         managesContextServerSide: Bool = false) {
        self.supportsImages = supportsImages
        self.contextTokens = contextTokens
        self.supportsEffort = supportsEffort
        self.prefersCompactSnapshots = prefersCompactSnapshots
        self.managesContextServerSide = managesContextServerSide
    }
}

nonisolated enum Availability: Sendable, Hashable {
    case available
    case unavailable(reason: String)

    var isAvailable: Bool { self == .available }
}

nonisolated enum StopReason: String, Sendable, Hashable, Codable {
    case endTurn
    case toolUse
    case maxTokens
    case pauseTurn
    case refusal
    case stopSequence
    case other
}

nonisolated struct TokenUsage: Sendable, Hashable, Codable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(inputTokens: a.inputTokens + b.inputTokens,
                   outputTokens: a.outputTokens + b.outputTokens,
                   cacheReadInputTokens: a.cacheReadInputTokens + b.cacheReadInputTokens,
                   cacheCreationInputTokens: a.cacheCreationInputTokens + b.cacheCreationInputTokens)
    }
}

/// Events streamed by a provider for one model turn.
nonisolated enum ProviderEvent: Sendable, Hashable {
    case textDelta(String)
    case thinkingSummary(String)
    case toolCall(ToolCall)
    /// A provider-specific block that belongs to the assistant message, in order.
    case opaque(OpaqueBlock)
    case turnEnded(StopReason)
    case usage(TokenUsage)
    /// Something the user should see in the transcript, e.g. the provider compacted the context.
    case notice(String)
}

nonisolated enum ProviderError: Error, Sendable, Hashable, LocalizedError {
    case unavailable(String)
    case contextOverflow
    case guardrailViolation(String)
    case unsupportedLanguage
    case rateLimited(retryAfter: TimeInterval?)
    case authentication(String)
    case badRequest(String)
    case refusal(category: String?)
    case server(status: Int, message: String)
    case network(String)
    case invalidResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unavailable(let r): String(localized: "Model unavailable: \(r)")
        case .contextOverflow: String(localized: "The conversation is too long for this model.")
        case .guardrailViolation(let m): String(localized: "The model's safety guardrails blocked this request. \(m)")
        case .unsupportedLanguage: String(localized: "The model doesn't support this language.")
        case .rateLimited: String(localized: "Rate limited by the model provider.")
        case .authentication(let m): String(localized: "Check your API key. \(m)")
        case .badRequest(let m): m
        case .refusal(let c): c.map { String(localized: "The model declined to continue (\($0)).") } ?? String(localized: "The model declined to continue.")
        case .server(let s, let m): String(localized: "Server error \(s): \(m)")
        case .network(let m): String(localized: "Network error: \(m)")
        case .invalidResponse(let m): String(localized: "Invalid response: \(m)")
        case .cancelled: String(localized: "Cancelled.")
        }
    }
}

/// A model the agent can run on. Apple's model is adapted through the Foundation Models
/// framework (#9); Claude through our own Messages API client (#8).
protocol AgentModelProvider: Sendable {
    var id: ProviderID { get }
    var capabilities: ProviderCapabilities { get }
    func isAvailable() async -> Availability
    func respond(to conversation: AgentConversation,
                 tools: [ToolSpec],
                 system: String) -> AsyncThrowingStream<ProviderEvent, Error>
}

/// Runs one tool call through the agent pipeline (registry, gating, redaction, transcript).
typealias ToolExecutor = @Sendable (ToolCall) async throws -> ToolResult

/// A provider whose framework runs the tool-calling loop itself (Foundation Models). The
/// session passes an executor so every call still goes through `ToolRegistry` (#9).
protocol ToolExecutingProvider: AgentModelProvider {
    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String,
                 executor: @escaping ToolExecutor) -> AsyncThrowingStream<ProviderEvent, Error>
}

/// Thrown by the session's executor to end a provider's internal loop early.
nonisolated enum AgentAbort: Error, Equatable {
    case budgetExhausted
    case noProgress(String)
    /// The user steered the task; the internal tool loop stops so the message can be added.
    case steered
}
