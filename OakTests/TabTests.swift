import Foundation
import Testing
@testable import Oak

/// Popups open as tabs that keep `window.opener` (#51).
@MainActor
@Suite(.serialized)
struct TabTests {
    private func click(_ engine: BrowserEngine, _ id: String) async throws -> ActionReport {
        let ref = try #require(try await engine.bridge.evaluate(
            "return window.__oak.refFor(document.getElementById(id));", args: ["id": .string(id)]).stringValue)
        return try await JSInputDriver(engine: engine).click(.ref(ref))
    }

    private func status(_ engine: BrowserEngine) async throws -> String {
        try await engine.bridge.evaluate("return document.getElementById('status').textContent;").stringValue ?? ""
    }

    @Test func signInPopupPostsBackToItsOpener() async throws {
        let engine = try await TestBrowser.serve("opener")
        engine.setUserInputLocked(true)
        let opened = try await click(engine, "signin")
        #expect(engine.tabs.count == 2)
        #expect(engine.title == "Sign in")
        #expect(opened.tabChange?.contains("popup opened as tab t2") == true)
        #expect(engine.tabInfos.last?.openerID == 1)

        let closed = try await click(engine, "approve")
        #expect(closed.tabChange?.contains("closed itself; now on t1") == true)
        #expect(engine.tabs.count == 1)
        #expect(try await status(engine) == "Signed in as Ada")
    }

    @Test func blankTargetLinkOpensATabAndToolsSwitchAndClose() async throws {
        let engine = try await TestBrowser.serve("opener")
        engine.setUserInputLocked(true)
        _ = try await click(engine, "docs")
        #expect(engine.tabs.count == 2)
        #expect(engine.url?.path == "/docs-page")
        #expect(BrowserTools.tabList(engine).contains("[t2] \"Docs\""))

        #expect(engine.activateTab(id: 1))
        #expect(engine.title == "Shop")
        #expect(engine.closeTab(id: 2))
        #expect(engine.tabs.count == 1)
        #expect(!engine.closeTab(id: 1), "the last tab stays open")
    }

    @Test func popupsWithoutAgentControlOrUserGestureAreBlocked() async throws {
        let engine = try await TestBrowser.serve("opener")
        _ = try await click(engine, "signin")
        #expect(engine.tabs.count == 1)
    }

    @Test func newTabsInheritTheInputLock() async throws {
        let engine = try await TestBrowser.serve("opener")
        engine.setUserInputLocked(true)
        _ = try await click(engine, "signin")
        #expect(engine.webView.isUserInputLocked)
        engine.setUserInputLocked(false)
        #expect(engine.tabs.allSatisfy { !$0.isUserInputLocked })
    }

    @Test func tabNumbersParse() {
        #expect(BrowserTools.tabNumber("t2") == 2)
        #expect(BrowserTools.tabNumber(" T10 ") == 10)
        #expect(BrowserTools.tabNumber("x") == nil)
    }
}
