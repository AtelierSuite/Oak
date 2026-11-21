import Foundation
import Testing
@testable import Oak

/// Actions wait for the page's network requests and DOM updates to go quiet (#47).
@MainActor
@Suite(.serialized)
struct PageSettleTests {
    private func clickButton(_ engine: BrowserEngine, _ id: String) async throws -> (ActionReport, Duration) {
        let ref = try #require(try await engine.bridge.evaluate(
            "return window.__oak.refFor(document.getElementById(id));", args: ["id": .string(id)]).stringValue)
        let input = JSInputDriver(engine: engine)
        let clock = ContinuousClock()
        let start = clock.now
        let report = try await input.click(.ref(ref))
        return (report, clock.now - start)
    }

    private func results(_ engine: BrowserEngine) async throws -> String {
        try await engine.bridge.evaluate("return document.getElementById('results').textContent;").stringValue ?? ""
    }

    @Test func waitsForFetchToRender() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let (report, elapsed) = try await clickButton(engine, "fetch")
        #expect(try await results(engine) == "Fetched")
        #expect(report.domChanged)
        #expect(report.stillBusy == nil)
        #expect(elapsed >= .milliseconds(1400))
    }

    @Test func waitsForXHRToRender() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let (report, _) = try await clickButton(engine, "xhr")
        #expect(try await results(engine) == "XHR")
        #expect(report.domChanged)
    }

    @Test func waitsWhileAriaBusy() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let (report, _) = try await clickButton(engine, "busy")
        #expect(try await results(engine) == "Busy done")
        #expect(report.domChanged)
    }

    @Test func actionWithNoEffectReturnsQuickly() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let (report, elapsed) = try await clickButton(engine, "noop")
        #expect(!report.domChanged)
        #expect(report.hadNoEffect)
        #expect(elapsed < .milliseconds(1200))
    }

    @Test func requestsFromBeforeTheActionAreIgnored() async throws {
        let engine = try await TestBrowser.serve("delayed?poll")
        let (_, elapsed) = try await clickButton(engine, "noop")
        #expect(elapsed < .milliseconds(1200))
    }

    @Test func endlessRequestHitsTheCapAndSaysSo() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let (report, elapsed) = try await clickButton(engine, "hang")
        #expect(elapsed >= .milliseconds(2900))
        #expect(elapsed < .seconds(6))
        let busy = try #require(report.stillBusy)
        #expect(busy.contains("1 network request"))
        #expect(report.text.contains("still busy"))
    }

    @Test func pageWorldCannotSeeOakHelpers() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let leaked = try await engine.webView.callAsyncJavaScript(
            "return typeof window.__oak;", arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(leaked == "undefined")
    }
}
