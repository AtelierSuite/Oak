import Foundation

/// Guardrails for acting inside the user's logged-in sessions (#15).
@MainActor
enum Guardrails {
    /// Purchases and payments: confirmation can't be turned off for these.
    static let purchase = pattern(
        words: ["buy", "pay", "purchase", "checkout", "transfer", "donate", "place (your |my |the )?order", "(complete|submit|confirm) (your |my |the )?(order|booking|reservation)",
                "order now", "place (your |my )?bid",
                "comprar", "pagar", "finalizar (compra|pedido)", "realizar pedido", "transferir", "acheter", "payer", "passer (la )?commande",
                "kaufen", "bezahlen", "(zahlungspflichtig|jetzt) bestellen", "überweisen", "acquista", "paga", "ordina ora"],
        text: ["購入(?!履歴|済)", "今すぐ買", "支払う", "支払いを", "決済(する|を|へ)", "レジに進", "注文(する|を確定|確定|を送信)", "予約(する|を確定|確定)", "送金", "振り込",
               "购买(?!记录)", "購買(?!紀錄)", "立即买", "立即買", "支付(?!方式)", "付款(?!方式)", "结算", "結帳", "结账", "下单", "下單", "提交(订单|訂單)", "转账", "轉帳",
               "구매(?! ?내역)", "결제(?! ?수단| ?내역)", "주문하기", "송금"])
    static let deletion = pattern(
        words: ["delete", "remove", "erase", "deactivate", "unsubscribe", "close (your |my |the )?account",
                "cancel (your |my |the )?(order|subscription|membership|booking|reservation|plan)",
                "eliminar", "borrar", "supprimer", "löschen", "entfernen", "elimina", "rimuovi", "excluir", "apagar", "remover"],
        text: ["削除", "消去", "退会", "解約", "注文を取り消", "删除", "刪除", "移除", "注销账", "삭제", "탈퇴", "🗑"])
    /// Other actions that reach people or commit to something.
    static let commitment = pattern(
        words: ["send", "post", "confirm", "enviar", "envoyer", "senden", "invia"],
        text: ["送信", "投稿する", "確定", "发送", "發送", "傳送", "发布", "發佈", "确认", "確認する", "보내기"])
    private static let areYouSure = pattern(words: ["are you sure", "really want", "can't be undone", "cannot be undone"],
                                            text: ["よろしいですか", "取り消せません", "确定要", "確定要", "정말"])

    private static func pattern(words: [String], text: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "\\b(" + words.joined(separator: "|") + ")\\b|" + text.joined(separator: "|"), options: [.caseInsensitive])
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        // Compatibility forms and invisible characters can hide a word from the pattern.
        let plain = s.precomposedStringWithCompatibilityMapping
            .replacing(/\p{Cf}/, with: "").replacing(/\s+/, with: " ")
        return re.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)) != nil
    }

    /// Whether activating something with this accessible name needs a prior confirm_action.
    static func needsConfirmation(name: String, requireConfirmation: Bool) -> Bool {
        matches(purchase, name) || (requireConfirmation && (matches(deletion, name) || matches(commitment, name)))
    }

    private static let purchaseVerbs: Set<String> = ["buy", "buynow", "buy-now", "purchase", "pay", "placeorder", "place-order", "transfer"]
    private static let deletionVerbs: Set<String> = ["delete", "remove", "destroy", "unsubscribe"]
    private static let verbParameters: Set<String> = ["action", "act", "do", "cmd", "op", "task", "method", "_method"]

    /// Whether opening this address would itself buy or delete something, such as `/item/3/delete`.
    static func needsConfirmation(url: String, requireConfirmation: Bool) -> Bool {
        guard let parts = URLComponents(string: url) else { return false }
        let verbs = requireConfirmation ? purchaseVerbs.union(deletionVerbs) : purchaseVerbs
        let segments = parts.path.lowercased().split(separator: "/").map { String($0.split(separator: ".").first ?? "") }
        if segments.contains(where: verbs.contains) { return true }
        return (parts.queryItems ?? []).contains { item in
            let name = item.name.lowercased(), value = item.value?.lowercased() ?? ""
            return verbParameters.contains(name) ? verbs.contains(value)
                : verbs.contains(name) && (["", "true", "yes"].contains(value) || Int(value) != nil)
        }
    }

    enum Finding: Equatable {
        case named(String)
        case address(String)
        case unclear

        var message: String {
            let ask = "Call confirm_action with a summary of exactly what will happen, and repeat this only if the user approves."
            return switch self {
            case .named(let name): "Blocked: \"\(name)\" looks like a purchase, message, deletion or account change. \(ask)"
            case .address(let url): "Blocked: opening \(url) looks like it buys or deletes something. \(ask)"
            case .unclear: "Blocked: Oak can't tell what this would do. Use a labelled button or link instead if there is one. Otherwise: \(ask)"
            }
        }
    }

    struct Action: Equatable {
        let name: String
        let input: JSONValue
        let finding: Finding
        let tab: Int
        let document: UUID
        let url: URL?
        let frames: [Int]
        let dialog: UUID?
        let targets: [JSONValue]

        @MainActor init(_ name: String, input: JSONValue, finding: Finding, browser: BrowserEngine, targets: [JSONValue] = []) {
            self.targets = targets
            self.name = name
            self.input = input
            self.finding = finding
            tab = browser.tabID(browser.webView)
            document = browser.webView.documentID
            url = browser.webView.url
            frames = browser.isolatedFrames.map(\.id)
            dialog = browser.pendingDialog?.id
        }

        var description: String {
            switch finding {
            case .named(let label): "\(name) · \(label.prefix(120))"
            case .address(let address): "\(name) · \(URL(string: address)?.host() ?? String(address.prefix(120)))"
            case .unclear: name
            }
        }
    }

    static let resubmissionMessage = "Blocked: this would send a submitted form again, which can repeat an order or payment. "
        + "Call confirm_action first, or navigate to the page's address instead."

    /// Rejects input that would buy, delete, send or do something Oak can't judge, unless the user
    /// has just approved it.
    static func actionGate(app: AppModel) -> (ToolCall, ToolSpec) async -> String? {
        { [weak app] call, _ in
            guard let app else { return nil }
            do {
                if call.name == "confirm_action" { return nil }
                if ["wait_for", "request_user_action"].contains(call.name),
                   let expression = call.input[call.name == "wait_for" ? "condition" : "until"]?.string("js_true"),
                   !ScriptGuard.isReadExpression(expression) {
                    return "Use a selector, text or URL condition. Arbitrary JavaScript cannot run repeatedly."
                }
                var targets: [JSONValue] = []
                guard let finding = try await finding(for: call, app: app, targets: &targets) else {
                    app.session.discardUnrelatedApproval(for: call.name)
                    return nil
                }
                let action = Action(call.name, input: call.input, finding: finding, browser: app.browser, targets: targets)
                return app.session.authorize(action) ? nil : finding.message
            } catch is CancellationError {
                return "Cancelled"
            } catch {
                return error.localizedDescription
            }
        }
    }

    private static func finding(for call: ToolCall, app: AppModel, targets: inout [JSONValue]) async throws -> Finding? {
        let input = call.input, browser = app.browser, strict = app.settings.requireConfirmation
        switch call.name {
        case "navigate":
            guard let url = input.string("url") else { return nil }
            return url.lowercased().contains("javascript:") ? .unclear
                : needsConfirmation(url: url, requireConfirmation: strict) ? .address(url) : nil
        case "eval_js":
            guard let script = input.string("script") else { return nil }
            return input["args"] == nil && ScriptGuard.isReadOnly(script) ? nil : .unclear
        case "dialog":
            guard input.string("action") == "accept", let dialog = browser.pendingDialog, dialog.kind != .alert else { return nil }
            if needsConfirmation(name: dialog.message, requireConfirmation: strict) { return .named(JSBridge.truncate(dialog.message, limit: 120)) }
            return matches(areYouSure, dialog.message) ? .unclear : nil
        default:
            break
        }

        var actions: [[String: JSONValue]] = []
        func target(_ kind: String) throws -> [String: JSONValue] {
            var action = try BrowserTools.target(input, browser, required: kind == "click")?.jsValue.objectValue ?? [:]
            action["kind"] = .string(kind)
            return action
        }
        switch call.name {
        case "click" where input.string("button") != "right":
            actions = [try target("click")]
        case "type":
            let click = try target("click?")
            if click.count > 1 { actions.append(click.merging(["kind": "click"]) { $1 }) }
            if input.bool("submit") == true {
                actions.append(try target("submit"))
            } else if input.string("text")?.contains(where: \.isNewline) == true {
                actions.append(try target("newline"))
            }
        case "press_key":
            guard let combo = input.string("keys").flatMap(KeyCombo.init(parsing:)) else { return nil }
            switch combo.key {
            case "Enter": actions = [["kind": "enter"]]
            case "Space": actions = [["kind": "space"]]
            case "Delete", "Backspace": actions = [["kind": "delete"]]
            case let key where key.count == 1 && !["/", "?"].contains(key) && !combo.ctrl && !combo.meta && !combo.alt:
                actions = [["kind": "character"]]
            default: return nil
            }
        case "select_option":
            guard let ref = input.string("ref"), let option = input.string("option") else { return nil }
            actions = [["kind": "option", "ref": .string(ref), "option": .string(option)]]
        case "request_secret":
            guard let ref = input.string("submit_ref"), !ref.isEmpty else { return nil }
            actions = [["kind": "click", "ref": .string(ref)]]
        default:
            return nil
        }
        guard !actions.isEmpty else { return nil }
        if browser.pendingDialog != nil { throw JSBridgeError.dialogOpened }
        for action in actions {
            for info in try await inspect(action, browser) {
                targets.append(info)
            }
        }
        return targets.lazy.compactMap { judge($0, requireConfirmation: strict) }.first
    }

    /// What the page says `action` would trigger, followed into cross-origin frames.
    private static func inspect(_ action: [String: JSONValue], _ browser: BrowserEngine, frame: Int? = nil, depth: Int = 0) async throws -> [JSONValue] {
        let info = try await browser.bridge.callHelper("actionInfo", [.object(action)], frame: frame, timeout: 5)
        if info["skip"]?.boolValue == true { return [] }
        guard let box = info["frame"]?.objectValue else { return [info] }
        var inner = action
        inner["ref"] = nil
        inner["x"] = box["x"]
        inner["y"] = box["y"]
        inner["box"] = .object(box)
        // The page can't say which registered frame this is, so every frame of its size is checked.
        var found: [JSONValue] = []
        if depth < 4 {
            for candidate in browser.isolatedFrames where candidate.id != frame {
                found += (try? await inspect(inner, browser, frame: candidate.id, depth: depth + 1)) ?? []
            }
        }
        return [info] + (found.isEmpty ? [["unclear": true]] : found)
    }

    private static func judge(_ info: JSONValue, requireConfirmation strict: Bool) -> Finding? {
        func strings(_ key: String) -> [String] { info[key]?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? [] }
        if let name = strings("names").first(where: { needsConfirmation(name: $0, requireConfirmation: strict) }) { return .named(name) }
        if let text = strings("context").first(where: { matches(purchase, $0) || (strict && matches(deletion, $0)) }) {
            return .named(JSBridge.truncate(text, limit: 120))
        }
        if let url = strings("urls").first(where: { needsConfirmation(url: $0, requireConfirmation: strict) }) { return .address(url) }
        if info["payment"]?.boolValue == true { return .named("card payment form") }
        if info["unclear"]?.boolValue == true { return .unclear }
        if strict, info["deletes"]?.boolValue == true || info["shortcut"]?.boolValue == true { return .unclear }
        return nil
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
