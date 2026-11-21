import Foundation
import Testing
@testable import Oak

/// Action reports list what appeared, changed or disappeared (#49).
@MainActor
@Suite(.serialized)
struct ActionChangesTests {
    private func click(_ engine: BrowserEngine, _ id: String) async throws -> ActionReport {
        let ref = try #require(try await engine.bridge.evaluate(
            "return window.__oak.refFor(document.getElementById(id));", args: ["id": .string(id)]).stringValue)
        return try await JSInputDriver(engine: engine).click(.ref(ref))
    }

    @Test func dialogAppears() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "open")
        #expect(report.changes.contains { $0.hasPrefix("+ [") && $0.contains("dialog \"Confirm order\"") })
        #expect(report.changes.contains { $0.hasPrefix("+ [") && $0.contains("button \"Confirm\"") })
        #expect(report.changes.contains("+ text \"Are you sure? · Confirm\"") || report.changes.contains { $0.contains("Are you sure?") })
    }

    @Test func expandedStateChangeIsReported() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "menu")
        #expect(report.changes.contains { $0.hasPrefix("~ [") && $0.contains("Menu (open)") && $0.contains("expanded") })
    }

    @Test func validationErrorAndInvalidFieldAreReported() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "submit")
        #expect(report.changes.contains { $0.hasPrefix("~ [") && $0.contains("Email") && $0.contains("invalid") })
        #expect(report.changes.contains("+ text \"Email is invalid\""))
    }

    @Test func removedElementIsReported() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "remove")
        #expect(report.changes.contains { $0.hasPrefix("- [") && $0.contains("Remove me") })
    }

    @Test func textChangeIsReported() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "add")
        #expect(report.changes == ["+ text \"1\""])
    }

    @Test func longListsAreCapped() async throws {
        let engine = try await TestBrowser.serve("changes")
        let report = try await click(engine, "many")
        #expect(report.changes.count == JSInputDriver.maxChangeLines + 1)
        #expect(report.changes.last?.contains("more changes; take a snapshot") == true)
    }

    @Test func noChangeMeansNoLines() async throws {
        let engine = try await TestBrowser.serve("delayed")
        let report = try await click(engine, "noop")
        #expect(report.changes.isEmpty)
    }
}
