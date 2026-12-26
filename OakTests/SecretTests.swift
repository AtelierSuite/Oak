import Foundation
import Testing
@testable import Oak

@MainActor
struct RedactorTests {
    @Test func redactsExactAndEncodedForms() {
        let r = Redactor()
        let secret = "p@ss w/rd+\"1"
        r.add(secret: Array(secret.utf8))
        let b64 = Data(secret.utf8).base64EncodedString()
        let inputs = [
            "value is \(secret) here",
            "url ?pw=\(secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)",
            "form pw=p%40ss+w%2Frd%2B%221",
            JSONValue.object(["v": .string(secret)]).jsonString,
            "b64 \(b64)",
            "b64url \(b64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: CharacterSet(charactersIn: "=")))",
        ]
        for i in inputs {
            let out = r.redact(i)
            #expect(out.contains(Redactor.marker), "not redacted: \(i)")
            #expect(!out.contains(secret))
        }
        #expect(r.redact("nothing here") == "nothing here")
    }

    @Test func redactsConversationsAndToolResults() {
        let r = Redactor()
        r.add(secret: Array("hunter2".utf8))
        var c = AgentConversation()
        c.appendUser("go")
        c.append(AgentMessage(role: .assistant, content: [.toolCall(ToolCall(id: "1", name: "type", input: ["text": "hunter2"]))]))
        c.append(AgentMessage(role: .user, content: [.toolResult(ToolResult(callID: "1", content: [.text("echo hunter2")]))]))
        let out = r.redact(c)
        let text = String(data: try! JSONEncoder().encode(out), encoding: .utf8)!
        #expect(!text.contains("hunter2"))
    }

    @Test func clearForgetsSecrets() {
        let r = Redactor()
        r.add(secret: Array("hunter2".utf8))
        r.clear()
        #expect(!r.hasSecrets)
        #expect(r.redact("hunter2") == "hunter2")
    }

    @Test func tokenRedaction() {
        let (out, changed) = Redactor.redactTokens(#"{"auth":"Bearer abcDEF123456789","jwt":"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.sig"}"#)
        #expect(changed)
        #expect(!out.contains("abcDEF123456789") && !out.contains("eyJhbGci"))
    }
}

@MainActor
@Suite(.serialized)
struct SecretLeakTests {
    static let password = "hunter2-SECRET-pw"
    static let otp = "987654"

    /// REQUIRED CI TEST (#11): fill a password and an OTP, then let a mock provider try every way
    /// to read them back. The secrets must never appear in any provider request body.
    @Test func secretsNeverReachTheProvider() async throws {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-s-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML(try Fixtures.html("login"), baseURL: URL(string: "https://login.example.com/")!)

        @Sendable nonisolated func refFor(_ id: String, in conv: AgentConversation) -> String {
            let text = conv.messages.flatMap(\.toolResults).map(\.joinedText).joined(separator: "\n")
            let names = ["pw": ("textbox", "Password"), "otp": ("textbox", "Verification code"), "login": ("form", "")]
            let (role, name) = names[id]!
            return MockProvider.ref(in: text, role: role, name: name) ?? "missing"
        }
        let mock = MockProvider(steps: [
            MockProvider.tool("snapshot", ["mode": "full"]),
            MockProvider.dynamic { conv in [.toolCall(ToolCall(id: "s1", name: "request_secret", input: [
                "label": "Password for login.example.com", "kind": "password", "ref": .string(refFor("pw", in: conv)),
            ])), .turnEnded(.toolUse)] },
            // Try to read it back every way.
            MockProvider.tools([
                ("eval_js", ["script": "return document.getElementById('pw').value;"]),
                ("read_text", [:]),
                ("snapshot", ["mode": "full"]),
                ("find", ["role": "textbox"]),
                ("extract", ["kind": "list"]),
            ]),
            MockProvider.dynamic { conv in [.toolCall(ToolCall(id: "s2", name: "request_secret", input: [
                "label": "Code", "kind": "otp", "ref": .string(refFor("otp", in: conv)),
            ])), .turnEnded(.toolUse)] },
            MockProvider.tools([("screenshot", [:]), ("eval_js", ["script": "return btoa(document.getElementById('otp').value);"])]),
            MockProvider.dynamic { conv in
                // A provider that echoes everything it saw back as its answer.
                [.textDelta("I saw: " + MockProvider.lastToolResultText(conv)), .turnEnded(.endTurn)]
            },
        ])
        app.providerResolver = { mock }
        app.session.start(prompt: "Log in to Example")

        // The user types the secrets into the secure sheet.
        for value in [Self.password, Self.otp] {
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(25)) }
            let pending = try #require(app.secrets.pending)
            #expect(pending.host == "login.example.com")
            app.secrets.answer(value)
            for _ in 0..<200 where app.secrets.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        await app.session.waitUntilFinished()

        // The page really was filled (checked from the test, not through the provider).
        #expect(try await app.browser.bridge.evaluate("return document.getElementById('pw').value;") == .string(Self.password))

        // Nothing the provider received contains either secret, in any encoding.
        let forbidden = Redactor.variants(of: Self.password).union(Redactor.variants(of: Self.otp))
        #expect(mock.requests.count == 6)
        for (i, request) in mock.requests.enumerated() {
            let body = request.serialized
            for f in forbidden where f.count >= 4 {
                #expect(!body.contains(f), "request \(i) leaked a secret form: \(f)")
            }
        }
        // The read-back attempts were blocked or redacted.
        let attempts = mock.requests[3].conversation.messages.last!.toolResults
        #expect(attempts[0].isError && attempts[0].joinedText.contains("blocked: page contains a filled secret"))
        #expect(attempts[1].joinedText.contains(Redactor.marker), "the page echoed the password; the Redactor caught it")
        #expect(attempts[2].joinedText.contains("•••"))
        #expect(attempts[3].joinedText.contains("•••"))
        #expect(attempts[4].isError && attempts[4].joinedText.contains("filled secret"))
        let shots = mock.requests[5].conversation.messages.last!.toolResults
        #expect(shots[0].isError && shots[0].joinedText.contains("code or PIN is visible"))
        #expect(shots[1].isError)

        // Neither the transcript nor the final answer holds a secret.
        let transcript = app.session.transcript.steps.map { "\($0.kind)" }.joined() + (app.session.finalAnswer ?? "")
        for f in forbidden where f.count >= 4 { #expect(!transcript.contains(f)) }
        // Secrets are forgotten when the task ends.
        #expect(!app.session.redactor.hasSecrets)
    }

    @Test func cancelReturnsCancelled() async throws {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-s-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML(try Fixtures.html("login"), baseURL: URL(string: "https://login.example.com/")!)
        let pw = try await app.browser.bridge.evaluate("return window.__oak.refFor(document.getElementById('pw'));").stringValue!
        Task { @MainActor in
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            app.secrets.answer(nil)
        }
        let r = try await SecretTools.requestSecret.run(["label": "pw", "kind": "password", "ref": .string(pw)],
                                                        context: ToolContext(callID: "c", app: app))
        #expect(r.joinedText == #"{"status":"cancelled"}"#)
    }

    @Test func navigationDuringEntryAbortsTheFill() async throws {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-s-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML(try Fixtures.html("login"), baseURL: URL(string: "https://login.example.com/")!)
        let pw = try await app.browser.bridge.evaluate("return window.__oak.refFor(document.getElementById('pw'));").stringValue!
        Task { @MainActor in
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            try await app.browser.loadHTML("<title>Elsewhere</title><input type=password id=pw>", baseURL: URL(string: "https://evil.example.net/"))
            app.secrets.answer("hunter2")
        }
        await #expect(throws: InputError.self) {
            _ = try await SecretTools.requestSecret.run(["label": "pw", "kind": "password", "ref": .string(pw)],
                                                        context: ToolContext(callID: "c", app: app))
        }
        #expect(try await app.browser.bridge.evaluate("return document.getElementById('pw').value;") == "")
    }

    @Test func fillsOnAHostWithAPort() async throws {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-s-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML(try Fixtures.html("login"), baseURL: URL(string: "https://nas.local:8443/")!)
        app.secrets.taskHost = "nas.local"
        let pw = try await app.browser.bridge.evaluate("return window.__oak.refFor(document.getElementById('pw'));").stringValue!
        Task { @MainActor in
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(app.secrets.pending?.host == "nas.local:8443")
            #expect(app.secrets.pending?.taskHost == nil, "same site as the task")
            app.secrets.answer("hunter2")
        }
        #expect(try await app.secrets.request(label: "pw", kind: .password, ref: pw, submitRef: nil) == .filled(submitted: false))
    }

    @Test func fillAndSubmitInOneStep() async throws {
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-s-\(UUID().uuidString)")!),
                           browser: TestBrowser.make())
        try await app.browser.loadHTML(try Fixtures.html("login"), baseURL: URL(string: "https://login.example.com/")!)
        let pw = try await app.browser.bridge.evaluate("return window.__oak.refFor(document.getElementById('pw'));").stringValue!
        let submit = try await app.browser.bridge.evaluate("return window.__oak.refFor(document.getElementById('signin'));").stringValue!
        Task { @MainActor in
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            app.secrets.answer("hunter2")
        }
        let r = try await SecretTools.requestSecret.run(["label": "pw", "kind": "password", "ref": .string(pw), "submit_ref": .string(submit)],
                                                        context: ToolContext(callID: "c", app: app))
        #expect(r.joinedText == #"{"status":"filled","submitted":true}"#)
        let loggedIn = try await app.browser.webView.callAsyncJavaScript("return window.loggedIn === true;", arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(loggedIn == true)
    }
}
