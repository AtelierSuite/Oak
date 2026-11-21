import Foundation
import Testing
@testable import Oak

/// Refs follow their element when the page re-renders it (#48).
@MainActor
@Suite(.serialized)
struct StaleRefTests {
    private func doneRefs(_ engine: BrowserEngine) async throws -> [String] {
        let snap = try await engine.observer.snapshot(mode: .full)
        return snap.elements.filter { $0.name == "Done" }.map(\.ref)
    }

    private func titles(_ engine: BrowserEngine) async throws -> String {
        try await engine.bridge.evaluate("return document.getElementById('list').innerText;").stringValue ?? ""
    }

    @Test func refFollowsReRenderedUniqueElement() async throws {
        let engine = try await TestBrowser.serve("rerender")
        let input = JSInputDriver(engine: engine)
        let refs = try await doneRefs(engine)
        #expect(refs.count == 3)
        // Every click re-renders all rows, so the first ref now points at a removed node. Its row
        // text ("Buy milk", now "Buy milk (done)") still tells it apart from the "Walk dog" rows.
        _ = try await input.click(.ref(refs[0]))
        let report = try await input.click(.ref(refs[0]))
        #expect(report.detail.contains("re-found"))
        #expect(try await titles(engine).contains("Buy milk (done)"))
    }

    @Test func ambiguousMatchFailsWithClearError() async throws {
        let engine = try await TestBrowser.serve("rerender")
        let input = JSInputDriver(engine: engine)
        let refs = try await doneRefs(engine)
        _ = try await input.click(.ref(refs[0]))
        do {
            _ = try await input.click(.ref(refs[1]))
            Issue.record("expected an error for an ambiguous re-rendered ref")
        } catch InputError.failed(let message) {
            #expect(message.contains("re-rendered"))
            #expect(message.contains("take a new snapshot"))
        }
        #expect(!(try await titles(engine).contains("Walk dog (done)")))
    }

    @Test func replacedButtonIsReFound() async throws {
        let engine = try await TestBrowser.serve("rerender")
        let input = JSInputDriver(engine: engine)
        let snap = try await engine.observer.snapshot(mode: .full)
        let save = try #require(snap.elements.first { $0.name == "Save" }?.ref)
        _ = try await input.click(.ref(save))
        let report = try await input.click(.ref(save))
        #expect(report.detail.contains("\(save) re-found"))
        #expect(try await engine.bridge.evaluate("return document.getElementById('out').textContent;") == "Saved")
    }

    @Test func liveRefsAreNotReportedAsReFound() async throws {
        let engine = try await TestBrowser.serve("rerender")
        let snap = try await engine.observer.snapshot(mode: .full)
        let heading = try #require(snap.elements.first { $0.role == "heading" }?.ref)
        let report = try await JSInputDriver(engine: engine).click(.ref(heading))
        #expect(!report.detail.contains("re-found"))
    }
}
