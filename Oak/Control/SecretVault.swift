import Foundation
import Observation

/// Asks the user for a secret in a native secure form and puts it into the page (#11). The value
/// never reaches a model provider, log or transcript.
@MainActor
@Observable
final class SecretVault {
    enum Kind: String, CaseIterable, Sendable { case password, otp, pin, other }

    struct Request: Identifiable, Equatable {
        let id = UUID()
        let label: String
        let kind: Kind
        let host: String
        /// The host where the task started, when different (shown as a warning).
        let taskHost: String?
    }

    /// The sheet the UI shows.
    private(set) var pending: Request?

    @ObservationIgnored unowned let browser: BrowserEngine
    @ObservationIgnored unowned let redactor: Redactor
    @ObservationIgnored private var continuation: CheckedContinuation<[UInt8]?, Never>?
    /// The host where the current task started.
    @ObservationIgnored var taskHost: String?

    init(browser: BrowserEngine, redactor: Redactor) {
        self.browser = browser
        self.redactor = redactor
    }

    enum Outcome: Equatable {
        case filled(submitted: Bool)
        case cancelled
    }

    /// Validates the target, shows the sheet, then fills (and optionally submits) in one step.
    func request(label: String, kind: Kind, ref: String, submitRef: String?) async throws -> Outcome {
        let info = try await browser.bridge.callHelper("secretTargetInfo", [.string(ref)])
        guard info["ok"]?.boolValue == true, let host = info["host"]?.stringValue else {
            throw InputError.failed(info["error"]?.stringValue ?? "Can't fill \(ref)")
        }
        let warnHost = taskHost.flatMap { $0.isEmpty || $0 == info["hostname"]?.stringValue ? nil : $0 }
        guard var secret = await ask(Request(label: label, kind: kind, host: host, taskHost: warnHost)) else {
            return .cancelled
        }
        defer { Self.zero(&secret) }
        // Register for redaction before the value touches the page.
        redactor.add(secret: secret)
        // Navigation race: the field's frame must still be on the host shown in the sheet.
        let current = try? await browser.bridge.callHelper("secretTargetInfo", [.string(ref)])
        guard current?["host"]?.stringValue == host else {
            throw InputError.failed("The page changed while you were entering the secret; nothing was filled.")
        }
        let value = String(decoding: secret, as: UTF8.self)
        if let frame = JSBridge.splitFrameRef(ref)?.frame {
            browser.webView.secretFrames.insert(frame)
        }
        let result = try await browser.bridge.callHelper("fillSecret", [
            .string(ref), .string(value), submitRef.map(JSONValue.string) ?? .null, .string(host),
        ], timeout: 15)
        guard result["ok"]?.boolValue == true else {
            throw InputError.failed(redactor.redact(result["error"]?.stringValue ?? "Couldn't fill the secret"))
        }
        let submitted = result["submitted"]?.boolValue ?? false
        if submitted {
            try? await Task.sleep(for: .milliseconds(300))
            if browser.isLoading { _ = await browser.waitFor([.navigationFinished], timeout: 15) }
        }
        return .filled(submitted: submitted)
    }

    private func ask(_ request: Request) async -> [UInt8]? {
        await withCheckedContinuation { c in
            continuation?.resume(returning: nil)
            continuation = c
            pending = request
        }
    }

    /// Called by the sheet. `value` nil = Cancel.
    func answer(_ value: String?) {
        pending = nil
        let bytes = value.map { Array($0.utf8) }
        continuation?.resume(returning: bytes)
        continuation = nil
    }

    /// Task end: cancel any open sheet and zero every secret.
    func endTask() {
        if continuation != nil { answer(nil) }
        redactor.clear()
        taskHost = nil
    }

    static func zero(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return }
            memset_s(base, buf.count, 0, buf.count)
        }
    }
}

/// `request_secret` (#11) and the gates that keep the agent from reading secrets back.
@MainActor
enum SecretTools {
    static let requestSecret = ClosureTool(ToolSpec(
        name: "request_secret",
        description: "Ask the user for a password, one-time code, PIN or other secret in a secure native form. The app fills it into the input (and clicks submit_ref right after, recommended). You never see the value.",
        inputSchema: .object(properties: [
            .init("label", .string(description: "e.g. 'Password for login.example.com'")),
            .init("kind", .string(description: nil, enumValues: SecretVault.Kind.allCases.map(\.rawValue))),
            .init("ref", .string(description: "Ref of the input to fill (from snapshot)")),
            .init("submit_ref", .string(description: "Ref of the button to click right after filling"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        try await run(input, c)
    }

    private static func run(_ input: JSONValue, _ c: ToolContext) async throws -> ToolResult {
        guard let app = c.app else { throw InputError.failed("No app") }
        let kind = SecretVault.Kind(rawValue: input.string("kind") ?? "") ?? .other
        app.session.setWaitingForUser(true)
        defer { app.session.setWaitingForUser(false) }
        let outcome = try await app.secrets.request(label: try input.requiredString("label"), kind: kind,
                                                    ref: try input.requiredString("ref"), submitRef: input.string("submit_ref"))
        switch outcome {
        case .cancelled: return .text(#"{"status":"cancelled"}"#)
        case .filled(let submitted): return .text(JSONValue.object(["status": "filled", "submitted": .bool(submitted)]).jsonString)
        }
    }

    /// Registry gate: while a filled secret is on the page, `eval_js` and `extract` are blocked, `read_text` is
    /// blocked on the secret's element or form, and `screenshot` is blocked while a visible
    /// non-password secret (OTP/PIN) is on screen.
    static func gate(app: AppModel) -> (ToolCall, ToolSpec) async -> String? {
        { [weak app] call, _ in
            guard let app, ["eval_js", "read_text", "extract", "screenshot"].contains(call.name) else { return nil }
            if app.browser.pendingDialog != nil { return JSBridgeError.dialogOpened.localizedDescription }
            let unavailable = "Blocked because Oak could not check the page for filled secrets."
            let guardInfo: JSONValue
            do {
                if call.name == "screenshot" {
                    let browser = app.browser
                    let tab = browser.webView
                    let frames = tab.secretFrames.union(browser.isolatedFrames.map(\.id))
                    for id in frames {
                        let info = try await browser.bridge.callHelper("secretGuard", [.null], frame: id, timeout: 5)
                        guard let visible = info["visibleNonPassword"]?.boolValue else { return unavailable }
                        if visible { return "blocked: a filled code or PIN is visible; scroll it off-screen or use snapshot" }
                    }
                    guard tab === browser.webView,
                          frames == tab.secretFrames.union(browser.isolatedFrames.map(\.id)) else { return unavailable }
                }
                let ref = call.name == "screenshot" ? JSONValue.null : call.input.string("ref").map(JSONValue.string) ?? .null
                guardInfo = try await app.browser.bridge.callHelper("secretGuard", [ref], timeout: 5)
            } catch let error as JSBridgeError {
                // Don't forward arbitrary JavaScript exception text from a secret check.
                if case .exception(let message) = error {
                    let noPage = "No page is loaded yet (navigate first)"
                    return message.contains(noPage) ? noPage : unavailable
                }
                return error.localizedDescription
            } catch is CancellationError {
                return "Cancelled"
            } catch {
                return unavailable
            }
            guard let hasSecret = guardInfo["hasSecret"]?.boolValue,
                  let targetContainsSecret = guardInfo["targetContainsSecret"]?.boolValue,
                  let visibleNonPassword = guardInfo["visibleNonPassword"]?.boolValue else { return unavailable }
            guard hasSecret else { return nil }
            switch call.name {
            case "eval_js", "extract":
                return "blocked: page contains a filled secret"
            case "read_text" where targetContainsSecret:
                return "blocked: page contains a filled secret"
            case "screenshot" where visibleNonPassword:
                return "blocked: a filled code or PIN is visible; scroll it off-screen or use snapshot"
            default:
                return nil
            }
        }
    }
}
