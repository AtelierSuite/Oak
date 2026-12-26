import CoreGraphics
import Foundation
import ImageIO
import Testing
import WebKit
@testable import Oak

@MainActor
@Suite(.serialized)
struct BrowserEngineTests {
    @Test func snapshotFindsShadowDOMAndIframeElements() async throws {
        let engine = try await TestBrowser.load("shadow-iframe")
        // Give the srcdoc iframe a moment to load.
        _ = await engine.waitFor([.jsTrue("document.getElementById('frame').contentDocument.querySelector('button') !== null")], timeout: 5)
        let snap = try await engine.observer.snapshot(mode: .full)
        let names = snap.elements.map(\.name)
        #expect(names.contains("Shadow button"))
        #expect(names.contains("Shadow input"))
        #expect(names.contains("Frame button"))
        #expect(names.contains("Frame query"))
        #expect(names.contains("About us"))
        #expect(!names.contains("Invisible"))
        #expect(!snap.text.contains("secret-token"), "hidden inputs are excluded")
        #expect(snap.text.contains(#"button "Shadow button""#))
        #expect(snap.text.contains("Page: \"Shadow and iframe\""))
    }

    @Test func targetedSearchAndTextOnlySnapshot() async throws {
        let engine = try await TestBrowser.load("shadow-iframe")
        _ = await engine.waitFor([.jsTrue("document.getElementById('frame').contentDocument.querySelector('button') !== null")], timeout: 5)
        let full = try await engine.observer.snapshot(mode: .full)
        let lean = try await engine.observer.snapshot(mode: .full, textOnly: true)
        #expect(lean.text == full.text)
        #expect(lean.elements.isEmpty)
        let matches = try await engine.observer.find(filters: ["role": "button", "text": "BUTTON"], limit: 10)
        for name in ["Shadow button", "Frame button"] {
            let item = try #require(full.elements.first { $0.name == name })
            #expect(matches.contains("[\(item.ref)] button"))
        }
        let one = try await engine.observer.find(filters: ["role": "button"], limit: 1)
        #expect(one.split(separator: "\n").count == 1)
        let link = try await engine.observer.find(filters: ["name": "about"], limit: 10)
        #expect(link.contains("About us") && link.contains("navigation"))
    }

    @Test func targetedSearchReachesBeyondSnapshotLimit() async throws {
        let engine = TestBrowser.make()
        let buttons = String(repeating: "<button>Other</button>", count: 800)
        let html = """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>button { display: block; height: 40px }</style>
            <main>\(buttons)<button>Last item</button></main>
            """
        try await engine.loadHTML(html, baseURL: Fixtures.baseURL)
        let compact = try await engine.observer.snapshot(mode: .compact, textOnly: true)
        #expect(!compact.text.contains("Last item"))
        let matches = try await engine.observer.find(filters: ["name": "last item"], limit: 1)
        #expect(matches.hasPrefix("[e"))
        #expect(matches.contains("Last item"))
        #expect(matches.contains("offscreen"))
    }

    @Test func refsAreStableAcrossSnapshots() async throws {
        let engine = try await TestBrowser.load("shadow-iframe")
        let a = try await engine.observer.snapshot(mode: .full)
        let b = try await engine.observer.snapshot(mode: .full)
        #expect(!a.elements.isEmpty)
        #expect(a.elements.map(\.ref) == b.elements.map(\.ref))
        #expect(Set(a.elements.map(\.ref)).count == a.elements.count, "refs are unique")
    }

    @Test func passwordAndSecretValuesAreMasked() async throws {
        let engine = try await TestBrowser.load("password")
        let secret = try await engine.observer.find(filters: ["text": "hunter2-PASSWORD"], limit: 1)
        #expect(!secret.contains("[e"))
        for mode in PageSnapshot.Mode.allCases {
            let snap = try await engine.observer.snapshot(mode: mode)
            #expect(!snap.text.contains("hunter2-PASSWORD"))
            #expect(!snap.text.contains("424242"))
            #expect(snap.text.contains("•••"))
            #expect(snap.text.contains("demo@example.com"), "ordinary values are shown")
        }
    }

    @Test func pageScriptsCannotSeeOrReplaceHelpers() async throws {
        let engine = try await TestBrowser.load("tamper")
        let probe = try await engine.webView.callAsyncJavaScript("return String(window.__probe);", arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(probe == "undefined")
        let snap = try await engine.observer.snapshot(mode: .full)
        #expect(!snap.text.contains("pwned"))
        #expect(snap.elements.contains { $0.name == "Real button" && $0.rect.width > 0 })
        // The page world's own __oak is the fake; ours is untouched in the oak world.
        let version = try await engine.bridge.evaluate("return window.__oak.version;")
        #expect(version == 1)
    }

    @Test func screenshotCoordinatesMapBackToElements() async throws {
        let engine = try await TestBrowser.load("grid", width: 390, height: 700)
        let shot = try await engine.observer.screenshot(maxDimension: 400)
        #expect(max(shot.pixelSize.width, shot.pixelSize.height) <= 400)
        let snap = try await engine.observer.snapshot(mode: .full)
        let image = try #require(Self.decode(shot.png))
        for (name, rgb) in [("Red", (255, 0, 0)), ("Green", (0, 255, 0)), ("Blue", (0, 0, 255))] {
            let el = try #require(snap.elements.first { $0.name == name })
            // Centre in screenshot pixels, as a model would report it.
            let px = CGPoint(x: el.rect.midX / shot.cssPerPixel, y: el.rect.midY / shot.cssPerPixel)
            let pixel = Self.pixel(image, at: px)
            #expect(abs(pixel.0 - rgb.0) < 40 && abs(pixel.1 - rgb.1) < 40 && abs(pixel.2 - rgb.2) < 40,
                    "screenshot pixel at \(name) centre is \(pixel)")
            let hit = try await engine.observer.element(atCSSPoint: CGPoint(x: px.x * shot.cssPerPixel, y: px.y * shot.cssPerPixel))
            #expect(hit?.ref == el.ref)
        }
    }

    @Test func waitForConditionsAndTimeout() async throws {
        let engine = try await TestBrowser.load("grid")
        _ = try await engine.bridge.evaluate("""
            setTimeout(() => { const d = document.createElement('div'); d.id = 'late'; d.textContent = 'Arrived'; document.body.appendChild(d); }, 300);
            return true;
            """)
        let outcome = await engine.waitFor([.selectorExists("#late")], timeout: 5)
        #expect(outcome == .matched(.selectorExists("#late")))
        let text = await engine.waitFor([.textAppears("Never shows")], timeout: 0.6)
        #expect(text == .timedOut)
        let url = await engine.waitFor([.urlMatches("fixture\\.test")], timeout: 1)
        #expect(url == .matched(.urlMatches("fixture\\.test")))
    }

    @Test func waitForSeesANavigationThatFinishesAfterSeveralTicks() async throws {
        let engine = try await TestBrowser.load("grid")
        let started = ContinuousClock.now
        Task { @MainActor in
            try await Task.sleep(for: .milliseconds(1300))
            engine.events.publish(.finished(nil))
        }
        #expect(await engine.waitFor([.navigationFinished], timeout: 8) == .matched(.navigationFinished))
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func waitForPollsInsteadOfSpinning() async throws {
        let engine = try await TestBrowser.load("grid")
        _ = await engine.waitFor([.jsTrue("(window.checks = (window.checks || 0) + 1) < 0")], timeout: 2)
        let checks = try await engine.bridge.evaluate("return window.checks;").intValue ?? 0
        #expect((3...8).contains(checks), "\(checks) checks in 2 s")
    }

    @Test func evaluateRunsInOakWorldWithArguments() async throws {
        let engine = try await TestBrowser.load("grid")
        let result = try await engine.bridge.evaluate("return {sum: a + b, s: text};", args: ["a": 2, "b": 3, "text": "x'\"); alert(1); //"])
        #expect(result == ["sum": 5, "s": "x'\"); alert(1); //"])
        await #expect(throws: JSBridgeError.self) {
            _ = try await engine.bridge.evaluate("throw new Error('boom');")
        }
        await #expect(throws: JSBridgeError.timeout(seconds: 0.3)) {
            _ = try await engine.bridge.evaluate("await new Promise(r => setTimeout(r, 5000)); return 1;", timeout: 0.3)
        }
        #expect(JSBridge.truncatedJSON(.string(String(repeating: "a", count: 30)), limit: 10).hasSuffix("characters]"))
    }

    @Test func dialogsAreRecordedForTheAgent() async throws {
        let engine = try await TestBrowser.load("grid")
        let app = AppModel(browser: engine)
        engine.agentHandlesDialogs = true
        // The dialog may interrupt this very call (dialogOpened), which is expected.
        _ = try? await engine.bridge.evaluate("setTimeout(() => { window.answer = confirm('Delete everything?'); }, 0); return 1;")
        for _ in 0..<50 where engine.pendingDialog == nil { try await Task.sleep(for: .milliseconds(50)) }
        let dialog = try #require(engine.pendingDialog)
        app.arbiter.beginTask()
        defer { app.arbiter.endTask() }
        let calls: [(String, JSONValue)] = [
            ("eval_js", ["script": "return document.title;"]),
            ("read_text", [:]), ("screenshot", [:]), ("extract", ["kind": "links"]),
            ("find", ["role": "button"])
        ]
        for (name, input) in calls {
            let result = await app.session.registry.run(ToolCall(id: name, name: name, input: input), app: app)
            #expect(result.isError && result.joinedText.contains("dialog tool"), "\(name): \(result.joinedText)")
            #expect(!result.joinedText.contains("<page_content"))
        }
        #expect(dialog.kind == .confirm)
        #expect(dialog.message == "Delete everything?")
        let snap = try await engine.observer.snapshot(mode: .compact)
        #expect(snap.text.contains("Pending dialog: confirm \"Delete everything?\""))
        try engine.resolveDialog(accept: false, text: nil)
        let answer = try await engine.bridge.evaluate("return window.answer;")
        #expect(answer == false)
    }

    @Test func secretGateReportsMissingFrame() async throws {
        let app = AppModel(browser: try await TestBrowser.load("grid"))
        for name in ["read_text", "extract"] {
            var input: [String: JSONValue] = ["ref": "f999:e1"]
            if name == "extract" { input["kind"] = "links" }
            let call = ToolCall(id: name, name: name, input: .object(input))
            let result = await app.session.registry.run(call, app: app)
            #expect(result.isError)
            #expect(result.joinedText == JSBridgeError.frameGone(999).localizedDescription)
        }
    }

    @Test func secretGateHidesUnexpectedScriptErrors() async throws {
        let engine = try await TestBrowser.load("grid")
        let app = AppModel(browser: engine)
        _ = try await engine.bridge.evaluate("""
            document.querySelectorAll = () => { throw new Error('sensitive fixture text'); };
            return true;
            """)
        let call = ToolCall(id: "read", name: "read_text", input: [:])
        let result = await app.session.registry.run(call, app: app)
        #expect(result.isError)
        #expect(result.joinedText.contains("could not check the page"))
        #expect(!result.joinedText.contains("sensitive fixture text"))
    }

    @Test func normalizesURLs() {
        #expect(BrowserEngine.normalizedURL("example.com")?.absoluteString == "https://example.com")
        #expect(BrowserEngine.normalizedURL("http://a.test/x")?.absoluteString == "http://a.test/x")
        #expect(BrowserEngine.normalizedURL("two words") == nil)
    }

    // MARK: Helpers

    static func decode(_ png: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func pixel(_ image: CGImage, at p: CGPoint) -> (Int, Int, Int) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Draw so that pixel (p.x, p.y) (top-left origin) lands at (0,0).
        ctx.draw(image, in: CGRect(x: -p.x.rounded(.down), y: -(CGFloat(image.height) - p.y.rounded(.down) - 1),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }
}
