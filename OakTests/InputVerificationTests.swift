import Foundation
import Testing
@testable import Oak

/// type/select_option read the field back; ignored JS clicks get a hint (#50).
@MainActor
@Suite(.serialized)
struct InputVerificationTests {
    private func ref(_ engine: BrowserEngine, _ id: String) async throws -> String {
        try #require(try await engine.bridge.evaluate(
            "return window.__oak.refFor(document.getElementById(id));", args: ["id": .string(id)]).stringValue)
    }

    @Test func exactValueHasNoNote() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).type("hello", into: .ref(try await ref(engine, "plain")), clearFirst: true)
        #expect(report.fieldNote == nil)
    }

    @Test func reformattedValueIsReported() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).type("5551234567", into: .ref(try await ref(engine, "phone")), clearFirst: true)
        #expect(report.fieldNote == "The page reformatted the field to \"(555) 123-4567\".")
    }

    @Test func truncatedValueIsReported() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).type("1234567", into: .ref(try await ref(engine, "zip")), clearFirst: true)
        let note = try #require(report.fieldNote)
        #expect(note.contains("\"12345\""))
        #expect(note.contains("rejected"))
    }

    @Test func secretFieldsReportOnlyLength() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).type("abcdef", into: .ref(try await ref(engine, "pw")), clearFirst: true)
        #expect(report.fieldNote == "The field holds 4 characters, not the 6 typed.")
        #expect(!(report.fieldNote ?? "").contains("abcd"))
    }

    @Test func selectionThatHoldsIsConfirmed() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).select(.ref(try await ref(engine, "size")), option: "Large")
        #expect(report.fieldNote == "Now selected: \"Large\".")
    }

    @Test func selectionResetByThePageIsReported() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).select(.ref(try await ref(engine, "locked")), option: "Express")
        #expect(report.fieldNote == "The page changed the selection to \"Standard\".")
    }

    @Test func ignoredClickGetsHandoffHint() async throws {
        let engine = try await TestBrowser.serve("inputs")
        let report = try await JSInputDriver(engine: engine).click(.ref(try await ref(engine, "trusted")))
        #expect(report.hadNoEffect)
        #expect(report.hint?.contains("request_user_action") == true)
        #expect(report.text.hasSuffix(JSInputDriver.untrustedClickHint))
    }

    @Test func noteWording() {
        #expect(JSInputDriver.typedValueNote(typed: "abc", actual: "xyzabc", clearFirst: false) == nil)
        #expect(JSInputDriver.typedValueNote(typed: "abc", actual: "xyzabc", clearFirst: true)?.contains("rejected") == true)
        #expect(JSInputDriver.typedValueNote(typed: "2026-01-02", actual: "20260102", clearFirst: true)?.contains("reformatted") == true)
    }
}
