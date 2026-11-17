#if DEBUG
import Foundation

/// Debug-only scenarios run at launch with `-OakHarness <name>`, for checks that must run in a
/// real window (the macOS VM). Results are written as JSON to
/// `<tmp>/oak-harness-<name>.json` and printed to the log.
@MainActor
enum DebugHarness {
    static func runIfRequested(app: AppModel) {
        guard let name = UserDefaults.standard.string(forKey: "OakHarness") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5)) // let the window appear
            var result: JSONValue
            do {
                switch name {
                case "nativeInput": result = try await nativeInputSpike(app)
                default: result = ["error": .string("unknown scenario \(name)")]
                }
            } catch {
                result = ["error": .string(error.localizedDescription)]
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "oak-harness-\(name).json")
            try? result.jsonData().write(to: url)
            print("OAK_HARNESS \(name) \(result.jsonString)")
        }
    }

    /// #5 spike: do NSEvents sent to the web view arrive as trusted input?
    static func nativeInputSpike(_ app: AppModel) async throws -> JSONValue {
        guard let url = Bundle.main.url(forResource: "spike", withExtension: "html") else {
            return ["error": "spike.html missing"]
        }
        let engine = app.browser
        try await engine.loadHTML(try String(contentsOf: url, encoding: .utf8), baseURL: URL(string: "https://spike.test/"))
        func ref(_ id: String) async throws -> String {
            try await engine.bridge.evaluate("return window.__oak.refFor(document.getElementById(id));", args: ["id": .string(id)]).stringValue ?? ""
        }
        let input = engine.input
        let driver = String(describing: type(of: input))
        var steps: [String: JSONValue] = [:]
        steps["click"] = .string(try await input.click(.ref(try await ref("btn"))).text)
        steps["hover"] = .string(try await input.hover(.ref(try await ref("box"))).text)
        steps["type"] = .string(try await input.type("Hi!", into: .ref(try await ref("field")), clearFirst: false).text)
        steps["enter"] = .string(try await input.press(KeyCombo(key: "Enter")).text)
        let state = try await engine.bridge.evaluate("""
            return {
              gatedVisible: getComputedStyle(document.getElementById('gated')).display !== 'none',
              fieldValue: document.getElementById('field').value,
            };
            """)
        let pageLog = try await engine.webView.callAsyncJavaScript("return JSON.stringify(window.log);", arguments: [:], in: nil, contentWorld: .page) as? String ?? "[]"
        let events = (try? JSONValue.parse(pageLog)) ?? []
        let all = events.arrayValue ?? []
        let untrusted = all.filter { $0["trusted"]?.boolValue == false }
        return [
            "driver": .string(driver),
            "steps": .object(steps),
            "gatedVisibleAfterClick": state["gatedVisible"] ?? .null,
            "fieldValue": state["fieldValue"] ?? .null,
            "eventCount": .number(Double(all.count)),
            "untrustedCount": .number(Double(untrusted.count)),
            "events": events,
        ]
    }
}
#endif
