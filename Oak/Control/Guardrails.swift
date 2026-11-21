import Foundation

/// Guardrails for acting inside the user's logged-in sessions (#15).
@MainActor
enum Guardrails {
    /// Names that suggest an irreversible or sensitive action.
    static let sensitive = try! NSRegularExpression(
        pattern: #"\b(buy|pay|place order|purchase|send|post|delete|remove|transfer|confirm)\b"#, options: [.caseInsensitive])
    /// Purchases and payments: confirmation can't be turned off for these.
    static let purchase = try! NSRegularExpression(
        pattern: #"\b(buy|pay|place order|purchase|checkout|transfer)\b"#, options: [.caseInsensitive])

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Whether a click on an element with this accessible name needs a prior confirm_action.
    static func needsConfirmation(name: String, requireConfirmation: Bool) -> Bool {
        requireConfirmation ? matches(sensitive, name) : matches(purchase, name)
    }

    /// The click backstop: rejects a sensitive click without a recent approval.
    static func clickGate(app: AppModel) -> (ToolCall, ToolSpec) async -> String? {
        { [weak app] call, _ in
            guard let app, call.name == "click", (call.input.string("button") ?? "left") == "left" else { return nil }
            let name: String
            if let ref = call.input.string("ref") {
                let split = JSBridge.splitFrameRef(ref)
                guard let r = try? await app.browser.bridge.evaluate(
                    "const el = window.__oak.resolve(ref); if (!el) { return null; } const c = el.closest('a,button,[role=button],input[type=submit],input[type=button]') || el; return window.__oak.accessibleName(c) || (c.value || '');",
                    args: ["ref": .string(split?.ref ?? ref)], frame: split?.frame, timeout: 5).stringValue else { return nil }
                name = r
            } else if let x = call.input.double("x"), let y = call.input.double("y") {
                let scale = app.browser.observer.lastScreenshot?.cssPerPixel ?? 1
                name = (try? await app.browser.observer.element(atCSSPoint: CGPoint(x: x * scale, y: y * scale)))?.name ?? ""
            } else {
                return nil
            }
            guard needsConfirmation(name: name, requireConfirmation: app.settings.requireConfirmation) else { return nil }
            if app.session.consumeApproval() { return nil }
            return "Blocked: \"\(name)\" looks like a purchase, message, deletion or account change. Call confirm_action with a summary of exactly what will happen, and click again only if the user approves."
        }
    }

    /// The navigation gate for a skill's `allowed-domains`.
    static func domainGate(allowed: [String], skill: String) -> (URL) -> String? {
        { url in
            if url.scheme == "about" { return nil }
            guard let host = url.host()?.lowercased() else {
                return "\(url.scheme ?? "this") URLs are outside /\(skill)'s allowed domains"
            }
            if allowed.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return nil }
            return "\(host) is outside the domains allowed by /\(skill) (\(allowed.joined(separator: ", ")))"
        }
    }
}
