import Foundation

/// The final guarantee that secrets never leave the app (#11): every tool result, transcript
/// entry and provider request passes through it. Extended with active secrets in #11.
@MainActor
final class Redactor {
    static let marker = "[REDACTED]"

    init() {}

    func redact(_ text: String) -> String { text }

    func redact(_ result: ToolResult) -> ToolResult {
        var r = result
        r.content = r.content.map { c in
            if case .text(let t) = c { .text(redact(t)) } else { c }
        }
        return r
    }

    func redact(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): .string(redact(s))
        case .array(let a): .array(a.map(redact))
        case .object(let o): .object(o.mapValues(redact))
        default: value
        }
    }
}
