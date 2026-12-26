import Foundation
import Testing
@testable import Oak

/// Cross-origin iframes show up in snapshots with frame-prefixed refs, and actions reach them (#52).
@MainActor
@Suite(.serialized)
struct CrossOriginFrameTests {
    private func load() async throws -> BrowserEngine {
        let engine = try await TestBrowser.serve("xframe")
        for _ in 0..<50 where engine.isolatedFrames.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        return engine
    }

    private func status(_ engine: BrowserEngine) async throws -> String {
        try await engine.bridge.evaluate("return document.getElementById('status').textContent;").stringValue ?? ""
    }

    @Test func theFrameIsCrossOriginAndRegisters() async throws {
        let engine = try await load()
        let reachable = try await engine.bridge.evaluate("return !!document.getElementById('pay').contentDocument;")
        #expect(reachable == false, "the fixture frame must be cross-origin")
        #expect(engine.isolatedFrames.count == 1)
    }

    @Test func snapshotListsFrameElementsWithPrefixedRefs() async throws {
        let engine = try await load()
        let snap = try await engine.observer.snapshot(mode: .full)
        let id = try #require(engine.isolatedFrames.first?.id)
        #expect(snap.text.contains("Frame f\(id) (cross-origin iframe, oak-test://payments/frame-form)"))
        let holder = try #require(snap.elements.first { $0.name == "Cardholder" })
        #expect(holder.ref.hasPrefix("f\(id):e"))
        #expect(snap.text.contains("[\(holder.ref)] textbox \"Cardholder\""))
    }

    @Test func findAndExtractInIsolatedFrame() async throws {
        let engine = try await load()
        let id = try #require(engine.isolatedFrames.first?.id)
        _ = try await engine.bridge.evaluate("""
            const list = document.createElement("ul");
            list.setAttribute("aria-label", "Plans");
            list.innerHTML = "<li>Monthly</li><li>Yearly</li>";
            document.body.appendChild(list);
            return true;
            """, frame: id)
        let found = try await engine.observer.find(filters: ["role": "list", "name": "Plans"], limit: 1)
        let ref = try #require(MockProvider.ref(in: found, role: "list", name: "Plans"))
        #expect(ref.hasPrefix("f\(id):"))
        let app = AppModel(browser: engine)
        let call = ToolCall(id: "plans", name: "extract", input: ["kind": "list", "ref": .string(ref)])
        let result = await app.session.registry.run(call, app: app)
        #expect(!result.isError && result.joinedText.contains("Monthly") && result.joinedText.contains("Yearly"))
    }

    @Test func typeSelectAndClickInsideTheFrame() async throws {
        let engine = try await load()
        let snap = try await engine.observer.snapshot(mode: .full)
        func ref(_ name: String) throws -> String { try #require(snap.elements.first { $0.name.hasPrefix(name) }?.ref) }
        let input = JSInputDriver(engine: engine)

        let typed = try await input.type("Ada", into: .ref(try ref("Cardholder")), clearFirst: true)
        #expect(typed.fieldNote == nil)
        #expect(!typed.hadNoEffect)
        let selected = try await input.select(.ref(try ref("Plan")), option: "Yearly")
        #expect(selected.fieldNote == "Now selected: \"Yearly\".")
        let clicked = try await input.click(.ref(try ref("Continue")))
        #expect(!clicked.hadNoEffect)
        #expect(clicked.changes.contains { $0.contains("Thanks, Ada") })
        #expect(try await status(engine) == "Paid by Ada (Yearly)")
    }

    @Test func aSecretFillsAFieldInTheFrame() async throws {
        let engine = try await load()
        let app = AppModel(browser: engine)
        app.secrets.taskHost = "fixtures"
        let snap = try await engine.observer.snapshot(mode: .full)
        let holder = try #require(snap.elements.first { $0.name == "Cardholder" }?.ref)
        let answer = Task { @MainActor in
            for _ in 0..<200 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(app.secrets.pending?.host == "payments")
            #expect(app.secrets.pending?.taskHost == "fixtures")
            app.secrets.answer("hunter2")
        }
        let gate = SecretTools.gate(app: app)
        let shot = ToolCall(id: "shot", name: "screenshot", input: [:])
        let spec = BrowserTools.screenshot.spec
        #expect(await gate(shot, spec) == nil)
        let outcome = try await app.secrets.request(label: "Card", kind: .other, ref: holder, submitRef: nil)
        try await answer.value
        #expect(outcome == .filled(submitted: false))
        #expect(await gate(shot, spec)?.contains("visible") == true)
        let id = try #require(engine.isolatedFrames.first?.id)
        #expect(try await engine.bridge.evaluate("return document.getElementById('holder').value;", frame: id) == "hunter2")
        engine.dropFrame(id)
        #expect(await gate(shot, spec) != nil)
    }

    @Test func readTextIncludesFrameText() async throws {
        let engine = try await load()
        let text = try await engine.observer.readText().text
        #expect(text.contains("Waiting for payment"))
        #expect(text.contains("Secure payment form"))
    }

    @Test func refsFromAGoneFrameFailClearly() async throws {
        let engine = try await load()
        let snap = try await engine.observer.snapshot(mode: .full)
        let holder = try #require(snap.elements.first { $0.name == "Cardholder" }?.ref)
        try await engine.navigate(to: FixtureServer.base + "delayed")
        do {
            _ = try await JSInputDriver(engine: engine).click(.ref(holder))
            Issue.record("expected the frame to be gone")
        } catch {
            #expect(error.localizedDescription.contains("is gone"))
        }
    }

    @Test func frameRefRouting() throws {
        #expect(JSBridge.splitFrameRef("f12:e3")?.frame == 12)
        #expect(JSBridge.splitFrameRef("f12:e3")?.ref == "e3")
        #expect(JSBridge.splitFrameRef("e3") == nil)
        let (frame, args) = try JSBridge.route([["ref": "f2:e9"], .string("x")])
        #expect(frame == 2)
        #expect(args[0]["ref"] == "e9")
        #expect(throws: JSBridgeError.self) { _ = try JSBridge.route([.string("f1:e1"), .string("f2:e2")]) }
    }
}
