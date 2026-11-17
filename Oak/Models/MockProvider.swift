import Foundation
import Synchronization

/// A scripted provider for tests, fixtures and offline development (#7, #16).
///
/// Each model turn runs the next script step, which sees the conversation so far and returns
/// the events to stream. Every request is recorded so tests can inspect exactly what would
/// have been sent to a model (#11's leak test relies on this).
final class MockProvider: AgentModelProvider, Sendable {
    struct Request: Sendable {
        let conversation: AgentConversation
        let tools: [ToolSpec]
        let system: String

        /// The request as JSON text, for "never appears in a request body" assertions.
        var serialized: String {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            let conv = (try? enc.encode(conversation)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // Images are base64 in JSON; text is what matters for leak checks.
            return system + "\n" + conv + "\n" + conversation.messages.flatMap(\.content).map(Self.text).joined(separator: "\n")
        }

        private static func text(_ b: ContentBlock) -> String {
            switch b {
            case .text(let t): t
            case .toolCall(let c): c.input.jsonString
            case .toolResult(let r): r.joinedText
            default: ""
            }
        }
    }

    typealias Step = @Sendable (AgentConversation) -> [ProviderEvent]

    let id: ProviderID
    let capabilities: ProviderCapabilities
    private let steps: [Step]
    private let state = Mutex<(index: Int, requests: [Request])>((0, []))
    private let availability: Availability
    /// Thrown instead of a turn, keyed by turn index (for error/escalation tests).
    private let errors: [Int: ProviderError]

    init(name: String = "mock",
         id: ProviderID? = nil,
         capabilities: ProviderCapabilities = ProviderCapabilities(supportsImages: true, contextTokens: 200_000, supportsEffort: false),
         availability: Availability = .available,
         errors: [Int: ProviderError] = [:],
         steps: [Step]) {
        self.id = id ?? .mock(name)
        self.capabilities = capabilities
        self.steps = steps
        self.availability = availability
        self.errors = errors
    }

    var requests: [Request] { state.withLock { $0.requests } }
    var turnCount: Int { state.withLock { $0.index } }

    func isAvailable() async -> Availability { availability }

    func respond(to conversation: AgentConversation, tools: [ToolSpec], system: String) -> AsyncThrowingStream<ProviderEvent, Error> {
        let index: Int = state.withLock { s in
            s.requests.append(Request(conversation: conversation, tools: tools, system: system))
            defer { s.index += 1 }
            return s.index
        }
        return AsyncThrowingStream { continuation in
            if let error = errors[index] {
                continuation.finish(throwing: error)
                return
            }
            let events: [ProviderEvent] = index < steps.count
                ? steps[index](conversation)
                : [.textDelta("(mock script exhausted)"), .turnEnded(.endTurn)]
            for e in events { continuation.yield(e) }
            continuation.finish()
        }
    }
}

// MARK: - Script helpers

extension MockProvider {
    /// A turn that calls tools.
    static func tools(_ calls: [(String, JSONValue)], text: String? = nil) -> Step {
        { conv in
            var events: [ProviderEvent] = []
            if let text { events.append(.textDelta(text)) }
            let turn = conv.messages.count
            for (i, call) in calls.enumerated() {
                events.append(.toolCall(ToolCall(id: "call_\(turn)_\(i)", name: call.0, input: call.1)))
            }
            events.append(.turnEnded(.toolUse))
            return events
        }
    }

    static func tool(_ name: String, _ input: JSONValue = [:], text: String? = nil) -> Step {
        tools([(name, input)], text: text)
    }

    /// A final answer.
    static func answer(_ text: String) -> Step {
        { _ in [.textDelta(text), .turnEnded(.endTurn)] }
    }

    /// A turn produced from the conversation (e.g. reading a ref out of the last snapshot).
    static func dynamic(_ body: @escaping @Sendable (AgentConversation) -> [ProviderEvent]) -> Step { body }

    /// The text of the most recent tool result.
    static func lastToolResultText(_ conv: AgentConversation) -> String {
        conv.messages.last?.toolResults.map(\.joinedText).joined(separator: "\n") ?? ""
    }

    /// Finds the ref of the first element line matching `role "name"` in the last tool result.
    static func ref(in text: String, role: String, name: String) -> String? {
        for line in text.split(separator: "\n") where line.contains("] \(role)") && line.contains("\"\(name)\"") {
            if let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]") {
                return String(line[line.index(after: open)..<close])
            }
        }
        return nil
    }
}
