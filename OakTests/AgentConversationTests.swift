import Foundation
import Testing
@testable import Oak

struct AgentConversationTests {
    @Test func roundTripsThroughCodable() throws {
        let thinking = Data(#"{"signature":"c2ln","thinking":"plan","type":"thinking"}"#.utf8)
        var conversation = AgentConversation()
        conversation.appendUser("Open example.com")
        conversation.append(AgentMessage(role: .assistant, content: [
            .opaque(OpaqueBlock(provider: "claude", kind: "thinking", payload: thinking)),
            .text("Navigating."),
            .toolCall(ToolCall(id: "tu_1", name: "navigate", input: ["url": "example.com"])),
        ]))
        conversation.append(AgentMessage(role: .user, content: [
            .toolResult(ToolResult(callID: "tu_1", content: [.text("ok"), .image(Data([0x89, 0x50]))])),
        ]))
        conversation.append(AgentMessage(role: .system, content: [.text("Budget nearly exhausted.")]))

        let data = try JSONEncoder().encode(conversation)
        let decoded = try JSONDecoder().decode(AgentConversation.self, from: data)
        #expect(decoded == conversation)

        // Opaque provider blocks keep their exact bytes.
        guard case .opaque(let block) = decoded.messages[1].content[0] else {
            Issue.record("expected opaque block"); return
        }
        #expect(block.payload == thinking)
        #expect(decoded.messages[1].toolCalls.first?.name == "navigate")
    }
}
