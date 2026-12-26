import Foundation
import WebKit
@testable import Oak

/// Serves fixtures at `oak-test://fixtures/<name>`, the eval site (`site-<name>.html`) at
/// `oak-test://site/<name>`, and a slow JSON endpoint at `/api/delay?ms=N&item=X&price=P`, so pages can make real fetch/XHR requests.
@MainActor
final class FixtureServer: NSObject, WKURLSchemeHandler {
    static let base = "oak-test://fixtures/"
    private var stopped: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "api/delay" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let ms = Int(query.first { $0.name == "ms" }?.value ?? "") ?? 0
            let item = query.first { $0.name == "item" }?.value ?? "item"
            let price = query.first { $0.name == "price" }?.value ?? "0.00"
            let id = ObjectIdentifier(task)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(ms))
                guard !self.stopped.contains(id) else { return }
                let body = (try? JSONSerialization.data(withJSONObject: ["item": item, "price": price])) ?? Data()
                Self.respond(task, url: url, type: "application/json", body: body)
            }
            return
        }
        let name = (url.host() == "site" ? "site-" : "") + (path.isEmpty ? "index" : path)
        guard let body = (try? Fixtures.html(name)) ?? (try? Fixtures.html("site-" + name)) else {
            Self.respond(task, url: url, status: 404, type: "text/html", body: Data("<title>Not found</title><h1>404</h1>".utf8))
            return
        }
        Self.respond(task, url: url, type: "text/html; charset=utf-8", body: Data(body.utf8))
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private static func respond(_ task: any WKURLSchemeTask, url: URL, status: Int = 200, type: String, body: Data) {
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": type, "Content-Length": "\(body.count)"])!)
        task.didReceive(body)
        task.didFinish()
    }
}

extension TestBrowser {
    /// An engine that loads `oak-test://fixtures/<name>` through `FixtureServer`.
    static func serve(_ name: String) async throws -> BrowserEngine {
        let engine = BrowserEngine(dataStore: .nonPersistent(), schemeHandlers: ["oak-test": FixtureServer()])
        host(engine)
        do {
            try await engine.navigate(to: FixtureServer.base + name)
        } catch BrowserError.navigationTimeout {
            // WebKit's network process sometimes stalls on a cold start; one retry.
            try await engine.navigate(to: FixtureServer.base + name)
        }
        return engine
    }
}
