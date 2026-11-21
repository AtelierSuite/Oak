import Foundation
import WebKit

enum JSBridgeError: Error, LocalizedError, Equatable {
    case timeout(seconds: Double)
    case exception(String)
    case noWebView
    /// A JS dialog opened while the script ran; the page is blocked until it is answered.
    case dialogOpened

    var errorDescription: String? {
        switch self {
        case .dialogOpened: "A JavaScript dialog opened; answer it with the dialog tool"
        case .timeout(let s): "JavaScript timed out after \(Int(s))s"
        case .exception(let m): "JavaScript error: \(m)"
        case .noWebView: "The web view is not available"
        }
    }
}

/// Runs app and agent JavaScript in the isolated `oak` content world.
///
/// Rules (#4): every script runs in `JSBridge.world`, never the page world, and data is
/// always passed through `arguments`; scripts are never built by string interpolation.
@MainActor
final class JSBridge {
    static let world = WKContentWorld.world(name: "oak")
    nonisolated static let resultCharacterLimit = 20_000
    nonisolated static let defaultTimeout: Double = 10

    weak var webView: WKWebView?
    private var inFlight: [UUID: AbortHandle] = [:]

    init(webView: WKWebView? = nil) {
        self.webView = webView
    }

    /// The helper library, injected at document start into the oak world on all frames.
    static let helpersScript: WKUserScript = {
        let source: String
        if let url = Bundle.main.url(forResource: "oak-helpers", withExtension: "js"),
           let s = try? String(contentsOf: url, encoding: .utf8) {
            source = s
        } else {
            assertionFailure("oak-helpers.js missing from bundle")
            source = ""
        }
        return WKUserScript(source: source, injectionTime: .atDocumentStart,
                            forMainFrameOnly: false, in: world)
    }()

    /// Counts the page's fetch/XHR requests for `quiet` (#47). The only script in the page world;
    /// it exposes nothing and only dispatches `oak:netstart`/`oak:netend` events.
    static let activityScript: WKUserScript = {
        let source = Bundle.main.url(forResource: "oak-activity", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        assert(!source.isEmpty, "oak-activity.js missing from bundle")
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }()

    /// Evaluates `script` as the body of an async function in the oak world of the main frame.
    /// `args` become local variables of that function.
    func evaluate(_ script: String, args: [String: JSONValue] = [:],
                  timeout: Double = JSBridge.defaultTimeout) async throws -> JSONValue {
        guard webView != nil else { throw JSBridgeError.noWebView }
        let id = UUID()
        let abort = AbortHandle()
        inFlight[id] = abort
        defer { inFlight[id] = nil }
        do {
            return try await withTimeout(timeout, abort: abort) { @MainActor [weak self] in
                guard let self else { throw JSBridgeError.noWebView }
                return try await self.rawEvaluate(script, args: args)
            }
        } catch is TimeoutError {
            throw JSBridgeError.timeout(seconds: timeout)
        }
    }

    /// Ends every in-flight evaluation with `error` (used when a modal JS dialog opens).
    func abortInFlight(_ error: JSBridgeError) {
        for handle in inFlight.values { handle.abort(error) }
    }

    private func rawEvaluate(_ script: String, args: [String: JSONValue]) async throws -> JSONValue {
        guard let webView else { throw JSBridgeError.noWebView }
        do {
            let result = try await webView.callAsyncJavaScript(
                script, arguments: args.mapValues(\.foundationObject), in: nil, contentWorld: JSBridge.world)
            return JSONValue(foundation: result)
        } catch {
            throw JSBridge.map(error)
        }
    }

    /// Calls `window.__oak.<function>(...args)` with positional arguments.
    func callHelper(_ function: String, _ arguments: [JSONValue] = [],
                    timeout: Double = JSBridge.defaultTimeout) async throws -> JSONValue {
        try await evaluate("if (!window.__oak) { throw new Error('No page is loaded yet (navigate first)'); } return window.__oak[fn].apply(null, args);",
                           args: ["fn": .string(function), "args": .array(arguments)],
                           timeout: timeout)
    }

    /// Serializes a result as JSON for the model, truncated with a marker.
    nonisolated static func truncatedJSON(_ value: JSONValue, limit: Int = resultCharacterLimit) -> String {
        truncate(value.jsonString, limit: limit)
    }

    nonisolated static func truncate(_ s: String, limit: Int) -> String {
        guard s.count > limit else { return s }
        return String(s.prefix(limit)) + "…[truncated \(s.count - limit) characters]"
    }

    private static func map(_ error: any Error) -> any Error {
        let ns = error as NSError
        if ns.domain == WKError.errorDomain {
            let message = (ns.userInfo["WKJavaScriptExceptionMessage"] as? String)
                ?? ns.localizedDescription
            return JSBridgeError.exception(message)
        }
        return error
    }
}
