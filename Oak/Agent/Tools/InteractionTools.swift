import Foundation

/// Tools that talk to the user (#7, #15).
@MainActor
enum InteractionTools {
    static func all() -> [any AgentTool] { [askUser, confirmAction] }

    static let askUser = ClosureTool(ToolSpec(
        name: "ask_user",
        description: "Ask the user a short clarifying question (never for passwords or codes; use request_secret). Returns their answer.",
        inputSchema: .object(properties: [
            .init("question", .string()),
            .init("choices", .array(items: .string(), description: "Optional answer choices"), required: false),
        ]),
        requiresPageLock: false)) { input, c in
        guard let session = c.app?.session else { throw InputError.failed("No session") }
        let choices = input["choices"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard let answer = await session.ask(try input.requiredString("question"), choices: choices) else {
            return .error("The user dismissed the question without answering.")
        }
        return .text("User answered: \(answer)")
    }

    static let confirmAction = ClosureTool(ToolSpec(
        name: "confirm_action",
        description: "Ask the user to approve an irreversible or sensitive action BEFORE doing it: purchases, payments, sending messages or posts, deleting data, changing account or security settings, granting permissions.",
        inputSchema: .object(properties: [
            .init("summary", .string(description: "Exactly what will happen, e.g. 'Place order for 2 blue mugs, $24.00'")),
        ]),
        requiresPageLock: false)) { input, c in
        guard let session = c.app?.session else { throw InputError.failed("No session") }
        let approved = await session.confirm(try input.requiredString("summary"))
        return approved ? .text("Approved by the user. Go ahead with exactly this action.")
                        : .error("The user declined. Do not perform this action.")
    }
}
