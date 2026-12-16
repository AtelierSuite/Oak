import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct ExtractionTests {
    private func extract(_ app: AppModel, _ args: JSONValue) async throws -> JSONValue {
        let call = ToolCall(id: "rows", name: "extract", input: args)
        let result = await app.session.registry.run(call, app: app)
        #expect(!result.isError, "\(result.joinedText)")
        #expect(result.joinedText.hasPrefix("<page_content "))
        return try JSONValue.parse(AgentSession.stripPageWrapper(result.joinedText))
    }

    @Test func listsAndLinks() async throws {
        let app = AppModel(browser: try await TestBrowser.load("site-list"))
        let first = try await extract(app, ["kind": "list", "limit": 2])
        #expect(first["rows"]?[0]?["text"] == "First item")
        #expect(first["rows"]?[1]?["href"] == "https://fixture.test/item?n=Second")
        #expect(first["remaining"] == "…3 more")
        #expect(first["next_offset"] == 2)
        let rest = try await extract(app, ["kind": "list", "offset": 2])
        #expect(rest["rows"]?[2]?["text"] == "Fifth item")
        #expect(rest["next_offset"] == nil)
        let links = try await extract(app, ["kind": "links"])
        #expect(links["rows"]?[5]?["text"] == "Next page")
        let grid = AppModel(browser: try await TestBrowser.load("grid"))
        let buttons = try await extract(grid, ["kind": "list", "limit": nil])
        #expect(buttons["rows"]?.arrayValue?.compactMap { $0["text"]?.stringValue } == ["Red", "Green", "Blue"])
    }

    @Test func scopedTablesRedactionAndLimits() async throws {
        let app = AppModel(browser: TestBrowser.make())
        let cells = String(repeating: "<td>item</td>", count: 15)
        try await app.browser.loadHTML("""
            <table><tr><th>Price</th></tr><tr>\(cells)</tr></table>
            <div role="table" aria-label="Orders">
            <div role="row"><div role="columnheader">Order</div></div>
            <div role="row"><div role="cell">Bearer abcdefghijkl</div></div></div>
            <a href="/order"><img alt="Parcel"></a>
            """, baseURL: Fixtures.baseURL)
        let table = try await extract(app, ["kind": "table"])
        #expect(table["rows"]?[0]?[0] == "Price")
        #expect(table["rows"]?[1]?[12] == "…3 more")
        let found = try await app.browser.observer.find(filters: ["role": "table", "name": "Orders"], limit: 1)
        let ref = try #require(MockProvider.ref(in: found, role: "table", name: "Orders"))
        let orders = try await extract(app, ["kind": "table", "ref": .string(ref)])
        #expect(orders["rows"]?[0]?[0] == "Order")
        #expect(orders["rows"]?[1]?[0] == "[REDACTED TOKEN]")
        let links = try await extract(app, ["kind": "links"])
        #expect(links["rows"]?[0]?["alt"] == "Parcel")
        try await app.browser.loadHTML("<ul><li data-oak-secret>private</li></ul>", baseURL: Fixtures.baseURL)
        let blocked = await app.session.registry.run(ToolCall(id: "x", name: "extract", input: ["kind": "list"]), app: app)
        #expect(blocked.isError && !blocked.joinedText.contains("private"))
    }

    @Test func openAIExtractsProductsThroughSession() async throws {
        let transport = FixtureTransport([.init(body: #"""
        data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"products","name":"extract","arguments":"{\"kind\":\"list\"}"}}
        data: {"type":"response.completed","response":{}}
        """#), .init(body: #"""
        data: {"type":"response.output_text.delta","delta":"Blue Mug is $12.00."}
        data: {"type":"response.completed","response":{}}
        """#)])
        let provider = OpenAIProvider(key: "fixture-key", model: "", transport: transport)
        let app = AppModel(browser: try await TestBrowser.load("site-results"))
        app.providerResolver = { provider }
        app.session.start(prompt: "How much is the Blue Mug?")
        await app.session.waitUntilFinished()
        #expect(app.session.finalAnswer == "Blue Mug is $12.00.")
        #expect(app.arbiter.state == .user)
        #expect(transport.requests.count == 2)
        let request = try JSONValue.parse(try #require(transport.requests.last?.httpBody))
        let output = try #require(request["input"]?.arrayValue?.last)
        #expect(output["type"] == "function_call_output")
        #expect(output["call_id"] == "products")
        let text = try #require(output["output"]?[0]?["text"]?.stringValue)
        #expect(text.hasPrefix("<page_content "))
        let products = try JSONValue.parse(AgentSession.stripPageWrapper(text))
        #expect(products["rows"]?[0]?["text"] == "Blue Mug — $12.00")
        #expect(products["rows"]?[4]?["href"] == "https://fixture.test/product?id=blue-bowl")
    }
}
