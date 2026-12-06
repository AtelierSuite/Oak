import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct InputDriverTests {
    private func setUp() async throws -> (BrowserEngine, JSInputDriver) {
        let engine = try await TestBrowser.load("forms")
        _ = await engine.waitFor([.selectorExists("#rinput")], timeout: 5)
        return (engine, JSInputDriver(engine: engine))
    }

    private func ref(_ engine: BrowserEngine, _ id: String) async throws -> String {
        try #require(try await engine.bridge.evaluate("return window.__oak.refFor(document.getElementById(id));",
                                                       args: ["id": .string(id)]).stringValue)
    }

    private func page(_ engine: BrowserEngine, _ expr: String) async throws -> JSONValue {
        // Page-world values (set by page scripts).
        let s = try await engine.webView.callAsyncJavaScript("return JSON.stringify(\(expr) ?? null);", arguments: [:],
                                                             in: nil, contentWorld: .page) as? String
        return try JSONValue.parse(s ?? "null")
    }

    @Test func plainFormTypeCheckAndSubmitWithEnter() async throws {
        let (engine, input) = try await setUp()
        let typed = try await input.type("Ada Lovelace", into: .ref(try await ref(engine, "name")), clearFirst: true)
        #expect(typed.domChanged)
        #expect(typed.focused?.contains("Name") == true)
        _ = try await input.click(.ref(try await ref(engine, "agree")))
        _ = try await input.type("Ada Lovelace", into: .ref(try await ref(engine, "name")), clearFirst: true)
        _ = try await input.press(try #require(KeyCombo(parsing: "Enter")))
        #expect(try await page(engine, "window.submitted") == ["name": "Ada Lovelace", "agree": true])
    }

    @Test func reactControlledInputUpdatesState() async throws {
        let (engine, input) = try await setUp()
        _ = try await input.type("hello react", into: .ref(try await ref(engine, "rinput")), clearFirst: false)
        let echo = try await engine.bridge.evaluate("return document.getElementById('echo').textContent;")
        #expect(echo == "Echo: hello react")
        // Clearing and retyping keeps React in sync.
        _ = try await input.type("bye", into: .ref(try await ref(engine, "rinput")), clearFirst: true)
        #expect(try await engine.bridge.evaluate("return document.getElementById('echo').textContent;") == "Echo: bye")
        let report = try await input.click(.ref(try await ref(engine, "rbtn")))
        #expect(report.domChanged)
        #expect(try await engine.bridge.evaluate("return document.getElementById('rbtn').textContent;") == "Clicked 1")
    }

    @Test func selectByValueOrLabel() async throws {
        let (engine, input) = try await setUp()
        let color = try await ref(engine, "color")
        _ = try await input.select(.ref(color), option: "Blue")
        #expect(try await engine.bridge.evaluate("return document.getElementById('colorOut').textContent;") == "b")
        _ = try await input.select(.ref(color), option: "g")
        #expect(try await engine.bridge.evaluate("return document.getElementById('color').value;") == "g")
        await #expect(throws: InputError.self) { _ = try await input.select(.ref(color), option: "Purple") }
    }

    @Test func overlayCoveringButtonIsReported() async throws {
        let (engine, input) = try await setUp()
        _ = try await engine.webView.callAsyncJavaScript("window.showOverlay();", arguments: [:], in: nil, contentWorld: .page)
        let covered = try await ref(engine, "covered")
        do {
            _ = try await input.click(.ref(covered))
            Issue.record("expected the overlay error")
        } catch InputError.failed(let message) {
            #expect(message.contains("covered by"))
            #expect(message.contains("cookies") || message.contains("Accept"))
        }
        #expect(try await page(engine, "window.coveredClicked") == .null)
        // Dismiss the banner, then the click works.
        _ = try await input.click(.ref(try await ref(engine, "accept")))
        _ = try await input.click(.ref(covered))
        #expect(try await page(engine, "window.coveredClicked") == true)
    }

    @Test func scrollAndOffscreenClick() async throws {
        let (engine, input) = try await setUp()
        let scrolled = try await input.scroll(nil, dx: 0, dy: 400)
        #expect(scrolled.domChanged == false)
        let y = try await engine.bridge.evaluate("return Math.round(document.scrollingElement.scrollTop);")
        #expect((y.doubleValue ?? 0) >= 300)
        _ = try await input.click(.ref(try await ref(engine, "far")))
        #expect(try await page(engine, "window.farClicked") == true)
    }

    @Test func clickAtScreenshotPoint() async throws {
        let (engine, input) = try await setUp()
        let snap = try await engine.observer.snapshot(mode: .full)
        let button = try #require(snap.elements.first { $0.name.hasPrefix("Clicked") })
        _ = try await input.click(.point(x: button.rect.midX, y: button.rect.midY))
        #expect(try await engine.bridge.evaluate("return document.getElementById('rbtn').textContent;") == "Clicked 1")
    }

    @Test func tabMovesFocusAndReportShowsIt() async throws {
        let (engine, input) = try await setUp()
        _ = try await input.click(.ref(try await ref(engine, "name")))
        let report = try await input.press(KeyCombo(key: "Tab"))
        #expect(report.focused?.contains("Agree") == true)
    }

    @Test func typeWithSubmitSubmitsFormInOneStep() async throws {
        let (engine, input) = try await setUp()
        let report = try await input.type("Grace", into: .ref(try await ref(engine, "name")), clearFirst: true, submit: true)
        #expect(report.detail.contains("submitted form") || report.detail.contains("pressed Enter"))
        #expect(try await page(engine, "window.submitted.name") == "Grace")
    }

    @Test func keyComboParsing() {
        #expect(KeyCombo(parsing: "Enter") == KeyCombo(key: "Enter"))
        #expect(KeyCombo(parsing: "Cmd+A") == KeyCombo(key: "A", meta: true))
        #expect(KeyCombo(parsing: "shift+tab") == KeyCombo(key: "Tab", shift: true))
        #expect(KeyCombo(parsing: "Ctrl+Alt+ArrowDown") == KeyCombo(key: "ArrowDown", ctrl: true, alt: true))
        #expect(KeyCombo(parsing: "Hyper+X") == nil)
        #expect(KeyCombo(parsing: "Banana") == nil)
    }
}
