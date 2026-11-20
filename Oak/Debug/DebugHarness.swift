#if DEBUG
import Foundation
#if os(macOS)
import AppKit
#endif

/// Debug-only scenarios run at launch with `-OakHarness <name>`, for checks that must run in a
/// real window (the macOS VM). Results are written as JSON to
/// `<tmp>/oak-harness-<name>.json` and printed to the log.
@MainActor
enum DebugHarness {
    static func runIfRequested(app: AppModel) {
        // `-OakStartURL <url>` opens a page at launch, for layout checks.
        if let start = UserDefaults.standard.string(forKey: "OakStartURL") {
            Task { _ = try? await app.browser.navigate(to: start) }
        }
        guard let name = UserDefaults.standard.string(forKey: "OakHarness") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5)) // let the window appear
            var result: JSONValue
            do {
                switch name {
                case "nativeInput": result = try await nativeInputSpike(app)
                case "lock": result = try await lockScenario(app)
                case "handoff": result = try await handoffScenario(app)
                case "skills": result = try importSampleSkill(app)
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

    /// #6: the page is locked while the agent has control, but the agent's input works; in a
    /// handoff the user can click and page-acting tools are rejected. Drives `OakUITests`.
    static func lockScenario(_ app: AppModel) async throws -> JSONValue {
        guard let url = Bundle.main.url(forResource: "lock", withExtension: "html") else { return ["error": "lock.html missing"] }
        let engine = app.browser
        try await engine.loadHTML(try String(contentsOf: url, encoding: .utf8), baseURL: URL(string: "https://lock.test/"))
        func setStatus(_ s: String) async {
            _ = try? await engine.bridge.evaluate("document.getElementById('status').textContent = s; return 1;", args: ["s": .string(s)])
        }
        let clickSpec = ToolSpec(name: "click", description: "", requiresPageLock: true)
        var out: [String: JSONValue] = [:]

        app.arbiter.beginTask()
        await setStatus("phase: agent")
        try await Task.sleep(for: .seconds(6)) // the UI test taps the button now; it must not count
        let countBefore = try await engine.bridge.evaluate("return document.getElementById('count').textContent;")
        let ref = try await engine.bridge.evaluate("return window.__oak.refFor(document.getElementById('count'));").stringValue ?? ""
        let report = try await engine.input.click(.ref(ref))
        let countAfter = try await engine.bridge.evaluate("return document.getElementById('count').textContent;")
        out["countAfterUserTapsWhileLocked"] = countBefore
        out["countAfterAgentClick"] = countAfter
        out["agentClick"] = .string(report.text)
        #if os(macOS)
        let center = NSPoint(x: engine.webView.bounds.midX, y: engine.webView.bounds.midY)
        out["hitTestWhileLocked"] = .bool(engine.webView.hitTest(center) != nil)
        #endif

        app.arbiter.beginHandoff(reason: "Tap the button yourself")
        let rejection = app.arbiter.rejection(for: clickSpec) ?? "allowed"
        out["clickToolDuringHandoff"] = .string(rejection)
        await setStatus("phase: handoff; agent click tool: " + rejection)
        try await Task.sleep(for: .seconds(8)) // the UI test taps; it must count
        out["countAfterHandoff"] = try await engine.bridge.evaluate("return document.getElementById('count').textContent;")
        app.arbiter.endHandoff()
        app.arbiter.endTask()
        await setStatus("phase: done")
        return .object(out)
    }

    /// #10: the agent can't pass an isTrusted gate, hands control to the user, and resumes
    /// automatically once the user taps. Drives `HandoffUITests`.
    static func handoffScenario(_ app: AppModel) async throws -> JSONValue {
        guard let url = Bundle.main.url(forResource: "handoff", withExtension: "html") else { return ["error": "handoff.html missing"] }
        let html = try String(contentsOf: url, encoding: .utf8)
        try await app.browser.loadHTML(html, baseURL: URL(string: "https://gate.test/"))
        let mock = MockProvider(name: "handoff", steps: [
            MockProvider.dynamic { _ in [.toolCall(ToolCall(id: "h1", name: "request_user_action", input: [
                "reason": "Tap “I am human” to continue", "until": ["selector_exists": "#verified"], "timeout_s": 120,
            ])), .turnEnded(.toolUse)] },
            MockProvider.dynamic { conv in
                [.textDelta("Handoff result: " + MockProvider.lastToolResultText(conv)), .turnEnded(.endTurn)]
            },
        ])
        app.providerResolver = { mock }
        app.session.start(prompt: "Get past the human check")
        await app.session.waitUntilFinished()
        return ["answer": .string(app.session.finalAnswer ?? "")]
    }

    /// #13: imports the sample skill and answers skill runs with a mock model. Drives `SkillsUITests`.
    static func importSampleSkill(_ app: AppModel) throws -> JSONValue {
        guard let src = Bundle.main.url(forResource: "hello-oak", withExtension: "md") else { return ["error": "sample missing"] }
        if app.skills.skill(named: "hello-oak") != nil { try app.skills.delete("hello-oak") }
        let dest = FileManager.default.temporaryDirectory.appending(path: "hello-oak.md")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: src, to: dest)
        try app.skills.importSkill(from: dest)
        let mock = MockProvider(name: "skills", steps: (0..<5).map { _ in
            MockProvider.dynamic { conv in
                let first = conv.messages.first?.text ?? ""
                let ran = first.contains("<skill name=\"hello-oak\">") ? "hello-oak ran" : "plain prompt"
                let args = first.components(separatedBy: "Arguments: ").dropFirst().first ?? "none"
                return [.textDelta("\(ran) with arguments: \(args)"), .turnEnded(.endTurn)]
            }
        })
        app.providerResolver = { mock }
        return ["imported": true]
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
