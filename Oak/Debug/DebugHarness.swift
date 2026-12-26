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
                case "gate": result = try await gateScenario(app)
                case "lock": result = try await lockScenario(app)
                case "handoff": result = try await handoffScenario(app)
                case "skills": result = try importSampleSkill(app)
                case "resultPages": result = resultPagesScenario(app)
                case "steps": result = stepsScenario(app)
                case "confirm": result = await confirmScenario(app)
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

    static func stepsScenario(_ app: AppModel) -> JSONValue {
        let t = app.session.transcript
        t.append(.userPrompt("Find the cheapest flight to Osaka next Friday"))
        t.append(.thought("I'll start on a flight search site."))
        t.append(.toolCall(name: "navigate", input: "{\"url\":\"https://example.com/flights\"}", result: "Loaded Flights", isError: false))
        t.append(.toolCall(name: "type", input: "{\"ref\":\"e12\",\"text\":\"Osaka\"}", result: "Typed", isError: false))
        t.append(.toolCall(name: "click", input: "{\"ref\":\"e20\"}", result: "Element not found", isError: true))
        t.append(.notice("Retrying with a fresh snapshot."))
        t.append(.answer("The cheapest is **¥18,400** on Peach, 07:10 departure."))
        return ["steps": .number(Double(t.steps.count))]
    }

    /// confirm_action prompts from the top bar; the answer reports the user's choice.
    static func confirmScenario(_ app: AppModel) async -> JSONValue {
        try? await app.browser.loadHTML("<title>Checkout</title><h1>Checkout</h1><p>2 blue mugs, $24.00</p>", baseURL: URL(string: "https://shop.example/"))
        let mock = MockProvider(name: "confirm", steps: [
            MockProvider.dynamic { _ in [.toolCall(ToolCall(id: "c1", name: "confirm_action", input: [
                "summary": "Place order for 2 blue mugs, $24.00",
            ])), .turnEnded(.toolUse)] },
            MockProvider.dynamic { conv in [.textDelta(MockProvider.lastToolResultText(conv)), .turnEnded(.endTurn)] },
        ])
        app.providerResolver = { mock }
        app.session.start(prompt: "Buy 2 blue mugs")
        await app.session.waitUntilFinished()
        return ["answer": .string(app.session.finalAnswer ?? "")]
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

    /// Drives `ResultPageUITests`: runs the 3 result-page prompts through Oak's real agent loop
    /// and renders each Markdown result webpage in the main WebView.
    static func resultPagesScenario(_ app: AppModel) -> JSONValue {
        app.providerResolver = {
            MockProvider(name: "resultPages", steps: [
                // Turn 1: pick the right source page for the user's prompt.
                MockProvider.dynamic { conv in
                    let p = (conv.messages.first?.text ?? "").lowercased()
                    if p.contains("ipados") {
                        let url = """
                        data:text/html,<title>iPadOS 27 Compatibility</title><main><h1>iPadOS 27</h1>\
                        <p>Supported models: iPad Pro (M4 and later), iPad Air (M2 and later), \
                        iPad mini (A17 Pro and later), and iPad (A16 and later).</p></main>
                        """
                        return [.toolCall(ToolCall(id: "r1", name: "navigate", input: ["url": .string(url)])), .turnEnded(.toolUse)]
                    } else if p.contains("hacker news") {
                        let url = """
                        data:text/html,<title>Hacker News</title><main><h1>Hacker News</h1><ol>\
                        <li><a href="https://example.com/1">Show HN: Oak Agentic Browser</a></li>\
                        <li><a href="https://example.com/2">Swift 6 Concurrency Deep Dive</a></li>\
                        <li><a href="https://example.com/3">WebKit Performance Improvements</a></li>\
                        <li><a href="https://example.com/4">Designing Fast Local-First Apps</a></li>\
                        <li><a href="https://example.com/5">SQLite Query Planner Internals</a></li>\
                        </ol></main>
                        """
                        return [.toolCall(ToolCall(id: "r1", name: "navigate", input: ["url": .string(url)])), .turnEnded(.toolUse)]
                    } else {
                        let url = """
                        data:text/html,<title>Atelier Releases</title><main><h1>Atelier Releases</h1>\
                        <p>Atelier Tables: 2.4.0, 2.3.1, 2.3.0</p>\
                        <p>Libretto: 1.9.2, 1.9.1, 1.9.0</p>\
                        <p>Dazzle: 3.2.0, 3.1.4, 3.1.3</p></main>
                        """
                        return [.toolCall(ToolCall(id: "r1", name: "navigate", input: ["url": .string(url)])), .turnEnded(.toolUse)]
                    }
                },
                // Turn 2: call present_result_page with prompt-tailored Markdown.
                MockProvider.dynamic { conv in
                    let p = (conv.messages.first?.text ?? "").lowercased()
                    if p.contains("ipados") {
                        let md = """
                        ## Supported iPad Models

                        iPadOS 27 supports the following iPad models:

                        - **iPad Pro**: M4 and later
                        - **iPad Air**: M2 and later
                        - **iPad mini**: A17 Pro and later
                        - **iPad**: A16 and later
                        """
                        return [.toolCall(ToolCall(id: "r2", name: "present_result_page", input: [
                            "title": "iPads Supporting iPadOS 27",
                            "markdown": .string(md),
                        ])), .turnEnded(.toolUse)]
                    } else if p.contains("hacker news") {
                        let md = """
                        Here are the top 5 stories currently on Hacker News:

                        1. [Show HN: Oak Agentic Browser](https://example.com/1)
                        2. [Swift 6 Concurrency Deep Dive](https://example.com/2)
                        3. [WebKit Performance Improvements](https://example.com/3)
                        4. [Designing Fast Local-First Apps](https://example.com/4)
                        5. [SQLite Query Planner Internals](https://example.com/5)
                        """
                        return [.toolCall(ToolCall(id: "r2", name: "present_result_page", input: [
                            "title": "Top 5 Hacker News Headlines",
                            "markdown": .string(md),
                        ])), .turnEnded(.toolUse)]
                    } else {
                        let md = """
                        | App | Latest | Previous | Third-Latest |
                        | :--- | :---: | :---: | :---: |
                        | **Atelier Tables** | `2.4.0` | `2.3.1` | `2.3.0` |
                        | **Libretto** | `1.9.2` | `1.9.1` | `1.9.0` |
                        | **Dazzle** | `3.2.0` | `3.1.4` | `3.1.3` |
                        """
                        return [.toolCall(ToolCall(id: "r2", name: "present_result_page", input: [
                            "title": "Latest Atelier App Versions",
                            "markdown": .string(md),
                        ])), .turnEnded(.toolUse)]
                    }
                },
                // Turn 3: concise final answer.
                MockProvider.dynamic { conv in
                    let p = (conv.messages.first?.text ?? "").lowercased()
                    let summary: String
                    if p.contains("ipados") {
                        summary = "Presented the list of iPads supporting iPadOS 27."
                    } else if p.contains("hacker news") {
                        summary = "Presented the top 5 Hacker News headlines."
                    } else {
                        summary = "Presented the last 3 versions of Atelier Tables, Libretto, and Dazzle in a table."
                    }
                    return [.textDelta(summary), .turnEnded(.endTurn)]
                },
            ])
        }
        return ["ready": true]
    }

    /// #15: a coordinate click on Buy inside a cross-origin frame waits for confirm_action, and lands after it.
    static func gateScenario(_ app: AppModel) async throws -> JSONValue {
        let frame = "<style>*{margin:0}button{width:200px;height:100px}</style><button onclick=\"this.textContent='Bought'\">Buy</button>"
        let encoded = frame.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        try await app.browser.loadHTML("<iframe style='position:fixed;left:0;top:100px;width:200px;height:100px;border:0' src='data:text/html,\(encoded)'></iframe>",
                                       baseURL: URL(string: "https://gate.test/"))
        let click = MockProvider.tool("click", ["x": 100, "y": 150])
        let mock = MockProvider(name: "gate", steps: [
            click, MockProvider.tool("snapshot", ["mode": "full"]),
            MockProvider.tool("confirm_action", ["summary": "Buy the item"]), click,
            MockProvider.tool("snapshot", ["mode": "full"]), MockProvider.answer("Done."),
        ])
        app.providerResolver = { mock }
        app.session.start(prompt: "Buy it")
        for _ in 0..<200 where app.session.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(50)) }
        app.session.answerConfirmation(true)
        await app.session.waitUntilFinished()
        let results = mock.requests.last?.conversation.messages.flatMap(\.toolResults).map(\.joinedText) ?? []
        return ["driver": .string(String(describing: Swift.type(of: app.browser.input))), "results": .array(results.map(JSONValue.string))]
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
        steps["newline"] = .string(try await input.type("a\nb", into: .ref(try await ref("chat")), clearFirst: false).text)
        let state = try await engine.bridge.evaluate("""
            return {
              gatedVisible: getComputedStyle(document.getElementById('gated')).display !== 'none',
              fieldValue: document.getElementById('field').value,
              chatValue: document.getElementById('chat').value,
              chatSent: document.getElementById('chat').dataset.sent === 'true',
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
            "chatValue": state["chatValue"] ?? .null,
            "chatSent": state["chatSent"] ?? .null,
            "eventCount": .number(Double(all.count)),
            "untrustedCount": .number(Double(untrusted.count)),
            "events": events,
        ]
    }
}
#endif
