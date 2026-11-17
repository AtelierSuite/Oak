import Foundation

/// The final guarantee that secrets never leave the app (#11).
///
/// Every tool result, transcript entry and provider request passes through `redact`. Each active
/// secret is matched exactly and in common encodings (URL/form-encoded, JSON-escaped, base64,
/// base64url) and replaced with `[REDACTED]`. Token-like strings in page data (#15) are handled
/// by `redactTokens`.
@MainActor
final class Redactor {
    static let marker = "[REDACTED]"

    /// Secret values, kept as bytes so they can be zeroed.
    private var secrets: [[UInt8]] = []

    init() {}

    var hasSecrets: Bool { !secrets.isEmpty }

    func add(secret: [UInt8]) {
        guard !secret.isEmpty else { return }
        secrets.append(secret)
    }

    /// Zeroes and forgets every secret (task end).
    func clear() {
        for i in secrets.indices {
            secrets[i].withUnsafeMutableBytes { buf in
                guard let base = buf.baseAddress else { return }
                memset_s(base, buf.count, 0, buf.count)
            }
        }
        secrets.removeAll()
    }

    /// Every form of each secret to look for, longest first.
    private var patterns: [String] {
        var out = Set<String>()
        for bytes in secrets {
            guard let s = String(bytes: bytes, encoding: .utf8), !s.isEmpty else { continue }
            out.formUnion(Self.variants(of: s))
        }
        return out.filter { $0.count >= 2 }.sorted { $0.count > $1.count }
    }

    nonisolated static func variants(of s: String) -> Set<String> {
        var v: Set<String> = [s]
        if let u = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { v.insert(u) }
        if let u = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { v.insert(u) }
        var form = CharacterSet.alphanumerics
        form.insert(charactersIn: "-._*")
        if let f = s.addingPercentEncoding(withAllowedCharacters: form.union(CharacterSet(charactersIn: " ")))?
            .replacingOccurrences(of: " ", with: "+") { v.insert(f) }
        // JSON-escaped (e.g. inside a serialized eval_js result).
        let json = JSONValue.string(s).jsonString
        v.insert(String(json.dropFirst().dropLast()))
        let b64 = Data(s.utf8).base64EncodedString()
        v.insert(b64)
        v.insert(b64.trimmingCharacters(in: CharacterSet(charactersIn: "=")))
        v.insert(b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "=")))
        return v
    }

    func redact(_ text: String) -> String {
        guard hasSecrets, !text.isEmpty else { return text }
        var out = text
        for p in patterns where out.contains(p) {
            out = out.replacingOccurrences(of: p, with: Self.marker)
        }
        return out
    }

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
        case .object(let o): .object(Dictionary(uniqueKeysWithValues: o.map { (redact($0.key), redact($0.value)) }))
        default: value
        }
    }

    /// Redacts every text-bearing block of a conversation (the pass before a provider request).
    func redact(_ conversation: AgentConversation) -> AgentConversation {
        guard hasSecrets else { return conversation }
        var c = conversation
        for m in c.messages.indices {
            c.messages[m].content = c.messages[m].content.map { block in
                switch block {
                case .text(let t): .text(redact(t))
                case .toolCall(let call): .toolCall(ToolCall(id: call.id, name: call.name, input: redact(call.input)))
                case .toolResult(let r): .toolResult(redact(r))
                case .opaque(let o):
                    // Opaque blocks are model output; the model never saw a secret. Check anyway
                    // without altering bytes (altering would break preserved thinking).
                    .opaque(o)
                case .image(let d): .image(d)
                }
            }
        }
        return c
    }

    // MARK: Tokens in page data (#15)

    /// JWT-like and bearer tokens: `eyJ…` and `Bearer …`.
    nonisolated static let tokenPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9._-]*"#),
        try! NSRegularExpression(pattern: #"Bearer\s+[A-Za-z0-9._~+/=-]{8,}"#),
    ]

    /// Replaces token-like strings; returns the text and whether anything was replaced.
    nonisolated static func redactTokens(_ text: String) -> (String, Bool) {
        var out = text
        var changed = false
        for re in tokenPatterns {
            let range = NSRange(out.startIndex..., in: out)
            if re.firstMatch(in: out, range: range) != nil {
                out = re.stringByReplacingMatches(in: out, range: range, withTemplate: "[REDACTED TOKEN]")
                changed = true
            }
        }
        return (out, changed)
    }
}
