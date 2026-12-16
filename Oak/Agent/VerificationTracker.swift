import Foundation

/// Notices when a task changed something (submitted a form, confirmed an action) and the agent
/// is about to finish without having looked at the result (#56).
nonisolated struct VerificationTracker: Sendable {
    /// Text was typed, an option chosen or an action confirmed since the last submit-like action.
    private var armed = false
    /// Something was changed and the page hasn't been observed since.
    private(set) var needsCheck = false
    private var nudged = false

    static let observationTools: Set<String> = ["extract", "find", "snapshot", "read_text", "screenshot", "wait_for", "eval_js"]

    static let nudge = "Before finishing: you changed something on the page (submitted a form or did an action "
        + "you confirmed) and haven't looked at the result since. Check that the page confirms it "
        + "(snapshot or read_text), then answer with the evidence you saw, such as confirmation text or "
        + "an order number, or say that you couldn't confirm it."

    mutating func record(name: String, input: JSONValue, result: ToolResult) {
        guard !result.isError else { return }
        if Self.observationTools.contains(name) {
            needsCheck = false
            return
        }
        switch name {
        case "type":
            if input.bool("submit") == true { needsCheck = true; armed = false } else { armed = true }
        case "select_option":
            armed = true
        case "click":
            if armed { needsCheck = true; armed = false }
        case "press_key":
            if armed, (input.string("keys") ?? "").lowercased().hasSuffix("enter") { needsCheck = true; armed = false }
        case "confirm_action":
            armed = true
        case "request_secret":
            if let submit = input.string("submit_ref"), !submit.isEmpty { needsCheck = true }
        default:
            break
        }
    }

    /// True once per task, when the agent tries to finish with an unchecked change.
    mutating func shouldNudge() -> Bool {
        guard needsCheck, !nudged else { return false }
        nudged = true
        return true
    }
}
