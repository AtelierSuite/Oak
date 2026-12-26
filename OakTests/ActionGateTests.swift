import Foundation
import Testing
import WebKit
@testable import Oak

/// Every route to a purchase or deletion asks first, and ordinary actions don't (#15).
@MainActor
@Suite(.serialized)
struct ActionGateTests {
    private func makeApp(_ body: String, requireConfirmation: Bool = true, engine: BrowserEngine? = nil) async throws -> AppModel {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "oak-gate-\(UUID().uuidString)")!)
        settings.requireConfirmation = requireConfirmation
        settings.historyRetention = .off
        let app = AppModel(settings: settings, browser: engine ?? TestBrowser.make())
        try await app.browser.loadHTML("""
            <!doctype html><meta name="viewport" content="width=device-width"><style>* { margin: 0 }</style>\(body)
            """, baseURL: Fixtures.baseURL)
        return app
    }

    private func verdict(_ app: AppModel, _ tool: String, _ input: JSONValue) async -> String? {
        await Guardrails.actionGate(app: app)(ToolCall(id: "c", name: tool, input: input),
                                              ToolSpec(name: tool, description: "", requiresPageLock: true))
    }

    private func ref(_ app: AppModel, _ selector: String, frame: Int? = nil) async throws -> JSONValue {
        let ref = try #require(try await app.browser.bridge.evaluate(
            "return window.__oak.refFor(document.querySelector(selector));", args: ["selector": .string(selector)], frame: frame).stringValue)
        return .string(frame.map { "f\($0):\(ref)" } ?? ref)
    }

    private func focus(_ app: AppModel, _ selector: String, frame: Int? = nil) async throws {
        _ = try await app.browser.bridge.evaluate("document.querySelector(selector).focus(); return 1;",
                                                  args: ["selector": .string(selector)], frame: frame)
    }

    // MARK: Cross-origin frames

    private func frameApp(_ inner: String) async throws -> AppModel {
        let html = "<!doctype html><style>*{margin:0}button,input{display:block;width:200px;height:50px;box-sizing:border-box}</style>" + inner
        let source = try #require(html.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let app = try await makeApp("""
            <iframe id="ad" style="position:fixed;left:0;top:400px;width:150px;height:90px;border:0" src="data:text/html,%3Cp%3EHello%3C%2Fp%3E"></iframe>
            <iframe id="shop" style="position:fixed;left:20px;top:80px;width:200px;height:200px;border:10px solid;padding:5px" src="data:text/html,\(source)"></iframe>
            """)
        for _ in 0..<50 where app.browser.isolatedFrames.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(app.browser.isolatedFrames.count == 2)
        return app
    }

    @Test func aPointInACrossOriginFrameIsJudgedByTheControlInside() async throws {
        let app = try await frameApp("<button>Buy</button><button>Details</button><button>Delete</button>")
        // The frame's content starts at (35, 95): its position plus border and padding.
        #expect(await verdict(app, "click", ["x": 60, "y": 120])?.contains("\"Buy\"") == true)
        #expect(await verdict(app, "click", ["x": 60, "y": 170]) == nil)
        #expect(await verdict(app, "click", ["x": 60, "y": 220])?.contains("\"Delete\"") == true)
        #expect(await verdict(app, "type", ["x": 60, "y": 120, "text": ""])?.contains("\"Buy\"") == true)
        #expect(await verdict(app, "click", ["x": 40, "y": 420]) == nil, "the other frame has nothing to press")
    }

    @Test func aFrameOakCannotSeeIntoAsks() async throws {
        let app = try await frameApp("<button>Details</button>")
        for frame in app.browser.isolatedFrames { app.browser.dropFrame(frame.id) }
        #expect(await verdict(app, "click", ["x": 60, "y": 120])?.contains("can't tell") == true)
    }

    @Test func enterInACrossOriginFrameIsJudgedInside() async throws {
        let app = try await frameApp("<form><input aria-label='Name'><button>Pay $5</button></form>")
        var shop: Int?
        for frame in app.browser.isolatedFrames {
            let has = try await app.browser.bridge.evaluate("return !!document.querySelector('form');", frame: frame.id)
            if has == true { shop = frame.id }
        }
        let frame = try #require(shop)
        #expect(await verdict(app, "type", ["ref": try await ref(app, "input", frame: frame), "text": "Ada", "submit": true])?.contains("Pay $5") == true)
        #expect(await verdict(app, "type", ["ref": try await ref(app, "input", frame: frame), "text": "Ada"]) == nil)
        #expect(await verdict(app, "type", ["x": 60, "y": 120, "text": "Ada", "submit": true])?.contains("Pay $5") == true)
        try await focus(app, "#shop")
        try await focus(app, "input", frame: frame)
        #expect(await verdict(app, "press_key", ["keys": "Enter"])?.contains("Pay $5") == true)
    }

    // MARK: Enter

    @Test(arguments: [
        ("<form><input id=t aria-label=Name><button>Place order</button></form>", "Place order"),
        ("<form><input id=t aria-label=Name><button type=button>Cancel</button><button>注文を確定する</button></form>", "注文を確定する"),
        ("<form id=f><input id=t aria-label=Name></form><button form=f>Delete account</button>", "Delete account"),
        ("<form action='/items/3/delete' method=post><input id=t aria-label=Reason><button>Go</button></form>", "/items/3/delete"),
        ("<form><input id=t aria-label=Name><input autocomplete=cc-number><button>Next</button></form>", "card payment form"),
        ("<form method=post><input id=t aria-label=Amount></form>", "can't tell"),
        ("<div><input id=t aria-label=Amount><div><button>Transfer</button></div></div>", "Transfer"),
        ("<div><textarea id=t aria-label=Message></textarea><button>Send</button></div>", "Send"),
        ("<form><button id=t>Buy now</button></form>", "Buy now"),
        ("<a id=t href='/account/delete'>More</a>", "/account/delete"),
        ("<form><label><input id=t type=checkbox> Gift</label><button>Purchase</button></form>", "Purchase"),
    ])
    func enterAsks(html: String, reason: String) async throws {
        let app = try await makeApp(html)
        try await focus(app, "#t")
        let result = await verdict(app, "press_key", ["keys": "Enter"])
        #expect(result?.contains(reason) == true, "\(result ?? "allowed")")
        if try await app.browser.bridge.evaluate("return document.getElementById('t').matches('input:not([type=checkbox])');") == true {
            #expect(await verdict(app, "type", ["ref": try await ref(app, "#t"), "text": "x", "submit": true]) != nil)
            #expect(await verdict(app, "type", ["text": "x\n"]) != nil)
            #expect(await verdict(app, "type", ["ref": try await ref(app, "#t"), "text": "x"]) == nil, "typing alone is fine")
        }
    }

    @Test(arguments: [
        "<form role=search><input id=t><button><svg></svg></button></form>",
        "<form><input id=t type=search placeholder='Buy or sell anything'></form>",
        "<form action='/results'><input id=t name=q></form>",
        "<form method=post><input id=t placeholder='商品を検索'></form>",
        "<input id=t role=combobox aria-label=City>",
        "<form><input id=t aria-label=Email><input type=password aria-label=Password><button>Sign in</button></form>",
        "<form><textarea id=t aria-label=Notes></textarea><button>Save</button></form>",
        "<button id=t>Show more</button>",
        "<a id=t href='/orders?page=2'>Next</a>",
    ])
    func enterStaysQuiet(html: String) async throws {
        let app = try await makeApp(html)
        try await focus(app, "#t")
        #expect(await verdict(app, "press_key", ["keys": "Enter"]) == nil)
    }

    @Test func newlinesInALongTextDontAskButSubmittingItDoes() async throws {
        let app = try await makeApp("<form><textarea id=t aria-label=Comment></textarea><button>Post</button></form>")
        let field = try await ref(app, "#t")
        #expect(await verdict(app, "type", ["ref": field, "text": "One\nTwo"]) == nil)
        #expect(await verdict(app, "type", ["ref": field, "text": "One", "submit": true])?.contains("Post") == true)
    }

    // MARK: Other keys

    @Test func keysThatActOutsideFieldsAsk() async throws {
        let app = try await makeApp("<input id=field aria-label=Name><button id=del>Delete</button><button id=ok>Details</button><div id=row tabindex=0>Mail</div>")
        try await focus(app, "#del")
        #expect(await verdict(app, "press_key", ["keys": "Space"])?.contains("Delete") == true)
        try await focus(app, "#ok")
        #expect(await verdict(app, "press_key", ["keys": "Space"]) == nil)
        try await focus(app, "#row")
        for key in ["Delete", "Backspace", "Cmd+Backspace", "#"] {
            #expect(await verdict(app, "press_key", ["keys": .string(key)])?.contains("can't tell") == true, "\(key)")
        }
        for key in ["Tab", "Escape", "ArrowDown", "PageDown", "Cmd+A", "/"] {
            #expect(await verdict(app, "press_key", ["keys": .string(key)]) == nil, "\(key)")
        }
        try await focus(app, "#field")
        for key in ["Delete", "Backspace", "a", "Space"] {
            #expect(await verdict(app, "press_key", ["keys": .string(key)]) == nil, "\(key) edits the field")
        }
    }

    // MARK: Clicks

    @Test(arguments: [
        ("<button id=t>B\u{00AD}uy now</button>", "uy now"),
        ("<button id=t aria-label=Next>Pay now</button>", "Pay now"),
        ("<button id=t class=btn-delete><svg width=20 height=20></svg></button>", "delete"),
        ("<button id=t><svg width=20 height=20></svg></button>", "can't tell"),
        ("<a id=t href='/cart?remove=12'>×</a>", "/cart?remove=12"),
        ("<div role=menuitem id=m><span id=t>削除</span></div>", "削除"),
        ("<div style='cursor:pointer'>Buy <b id=t>$5</b></div>", "Buy $5"),
        ("<div role=dialog><p>Delete this photo?</p><button id=t>OK</button></div>", "Delete this photo?"),
        ("<form><input name=cardnumber aria-label=Card><button id=t>Continue</button></form>", "card payment form"),
        ("<button id=t>立即购买</button>", "立即购买"),
        ("<button id=t>Jetzt kaufen</button>", "Jetzt kaufen"),
    ])
    func clickAsks(html: String, reason: String) async throws {
        let app = try await makeApp(html)
        let target = try await ref(app, "#t")
        for input: JSONValue in [["ref": target], ["ref": target, "button": "middle"], ["ref": target, "click_count": 2]] {
            let result = await verdict(app, "click", input)
            #expect(result?.contains(reason) == true, "\(result ?? "allowed")")
        }
        #expect(await verdict(app, "request_secret", ["ref": "e0", "submit_ref": target]) != nil)
    }

    @Test(arguments: [
        "<button id=t>Add to cart</button>",
        "<button id=t class=icon-menu><svg width=20 height=20></svg></button>",
        "<div role=dialog><p>Weekly offers</p><button id=t>×</button></div>",
        "<div role=dialog><p>We use cookies.</p><button id=t>OK</button></div>",
        "<form role=search><input><button id=t><svg width=20 height=20></svg></button></form>",
        "<label>Transfer amount <input id=t></label>",
        "<a id=t href='/help/how-to-delete-an-item'>Help</a>",
        "<a id=t href='/orders'>注文履歴</a>",
        "<a id=t href='/history'>購入履歴</a>",
        "<p id=t>Our shop has sold things people buy, pay for and send to friends for more than forty years now.</p>",
    ])
    func clickStaysQuiet(html: String) async throws {
        let app = try await makeApp(html)
        #expect(await verdict(app, "click", ["ref": try await ref(app, "#t")]) == nil)
    }

    @Test func optionsAreJudgedByTheirLabel() async throws {
        let app = try await makeApp("<select id=t onchange='this.form.submit()'><option>Choose</option><option value=1>Archive</option><option value=2>Delete</option></select>")
        let select = try await ref(app, "#t")
        #expect(await verdict(app, "select_option", ["ref": select, "option": "2"])?.contains("Delete") == true)
        #expect(await verdict(app, "select_option", ["ref": select, "option": "Archive"]) == nil)
    }

    @Test func purchasesAskEvenWhenConfirmationIsOff() async throws {
        let app = try await makeApp("<form><input id=t aria-label=Name><button>Buy</button></form><button id=d>Delete</button>", requireConfirmation: false)
        #expect(await verdict(app, "type", ["ref": try await ref(app, "#t"), "text": "x", "submit": true]) != nil)
        #expect(await verdict(app, "click", ["ref": try await ref(app, "#d")]) == nil)
        #expect(await verdict(app, "eval_js", ["script": "document.forms[0].submit()"]) != nil)
    }

    // MARK: Addresses, dialogs, resubmission

    @Test func addressesThatActAsk() async throws {
        let app = try await makeApp("<p>Hi</p>")
        for url in ["shop.test/buy/12", "https://shop.test/item.php?action=delete&id=3", "https://shop.test/cart?remove=3", "javascript:document.forms[0].submit()"] {
            #expect(await verdict(app, "navigate", ["url": .string(url)]) != nil, "\(url)")
        }
        for url in ["example.com", "https://shop.test/search?q=buy+mugs", "https://shop.test/checkout", "https://shop.test/buy-iphone/17", "https://docs.test/how-to-delete"] {
            #expect(await verdict(app, "navigate", ["url": .string(url)]) == nil, "\(url)")
        }
    }

    private func openDialog(_ app: AppModel, _ message: String) async throws {
        app.browser.agentHandlesDialogs = true
        Task { _ = try? await app.browser.webView.callAsyncJavaScript("window.answer = confirm(m);", arguments: ["m": message], in: nil, contentWorld: .page) }
        for _ in 0..<100 where app.browser.pendingDialog == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(app.browser.pendingDialog != nil)
    }

    @Test(arguments: [("Delete this item?", true), ("本当によろしいですか？", true), ("Leave this page?", false)])
    func acceptingAPageDialogIsJudgedByItsText(message: String, asks: Bool) async throws {
        let app = try await makeApp("<p>Hi</p>")
        try await openDialog(app, message)
        #expect((await verdict(app, "dialog", ["action": "accept"]) != nil) == asks)
        #expect(await verdict(app, "dialog", ["action": "dismiss"]) == nil)
        try app.browser.resolveDialog(accept: false, text: nil)
    }

    private func decide(_ app: AppModel, approve: Bool) async throws {
        let confirmation = Task { await app.session.confirm("Review action") }
        for _ in 0..<100 where app.session.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(app.session.pendingConfirmation != nil)
        app.session.answerConfirmation(approve)
        #expect(await confirmation.value == approve)
    }

    @Test func approvalIsBoundToOneActionAndDocument() async throws {
        let app = try await makeApp("<button id=t>Delete</button><button id=b>Buy</button>")
        let delete: JSONValue = ["ref": try await ref(app, "#t")]
        let buy: JSONValue = ["ref": try await ref(app, "#b")]
        #expect(await verdict(app, "click", delete) != nil)
        try await decide(app, approve: true)
        #expect(await verdict(app, "click", buy) != nil)
        #expect(await verdict(app, "click", delete) != nil)
        try await decide(app, approve: true)
        #expect(await verdict(app, "click", delete) == nil)
        #expect(await verdict(app, "click", delete) != nil)
        try await decide(app, approve: true)
        try await app.browser.loadHTML("<button id=t>Delete</button>", baseURL: URL(string: "https://other.test")!)
        let other: JSONValue = ["ref": try await ref(app, "#t")]
        #expect(await verdict(app, "click", other) != nil)
    }

    @Test func approvalCannotMoveToAnotherScriptOrAReplacementButton() async throws {
        let app = try await makeApp("<button style='width:100px;height:60px'>Buy</button>")
        let point: JSONValue = ["x": 25, "y": 25]
        #expect(await verdict(app, "click", point) != nil)
        try await decide(app, approve: true)
        _ = try await app.browser.bridge.evaluate("const b = document.querySelector('button'); b.replaceWith(b.cloneNode(true)); return true;")
        #expect(await verdict(app, "click", point) != nil)
        #expect(await verdict(app, "eval_js", ["script": "document.forms[0].requestSubmit()"]) != nil)
        try await decide(app, approve: true)
        #expect(await verdict(app, "eval_js", ["script": "document.forms[1].requestSubmit()"]) != nil)
    }

    @Test func decliningADialogCannotInheritAnEarlierApproval() async throws {
        let app = try await makeApp("<button id=t>Delete</button>")
        let delete: JSONValue = ["ref": try await ref(app, "#t")]
        #expect(await verdict(app, "click", delete) != nil)
        try await decide(app, approve: true)
        #expect(await verdict(app, "click", delete) == nil)
        try await openDialog(app, "Delete this item?")
        #expect(await verdict(app, "dialog", ["action": "accept"]) != nil)
        try await decide(app, approve: false)
        #expect(await verdict(app, "dialog", ["action": "accept"]) != nil)
        try await decide(app, approve: true)
        #expect(await verdict(app, "dialog", ["action": "accept"]) == nil)
        try app.browser.resolveDialog(accept: false, text: nil)
    }

    @Test func aSubmittedFormIsNotSentAgainByReloading() async throws {
        let engine = BrowserEngine(dataStore: .nonPersistent(), schemeHandlers: ["oak-test": FixtureServer()])
        TestBrowser.host(engine)
        try await engine.navigate(to: FixtureServer.base + "grid")
        #expect(await engine.reload() == nil)
        let stream = engine.events.stream()
        _ = try await engine.webView.callAsyncJavaScript("""
            const f = document.createElement('form'); f.method = 'post'; f.action = '/delayed';
            document.body.append(f); f.submit();
            """, arguments: [:], in: nil, contentWorld: .page)
        _ = await BrowserEngine.firstOutcome(in: stream, within: .seconds(10))
        #expect(engine.url?.path == "/delayed")
        var asked = 0
        engine.resubmissionGate = { url, operation in
            #expect(url.path == "/delayed")
            #expect(operation == "reload")
            asked += 1
            return "no"
        }
        #expect(await engine.reload() == "no")
        #expect(asked == 1)
        engine.resubmissionGate = { _, _ in nil }
        #expect(await engine.reload() == nil)
    }

    // MARK: Scripts

    @Test(arguments: [
        "document.querySelector('button').click()",
        "document.forms[0].submit()",
        "document.forms[0].requestSubmit();",
        "const b = document.querySelector('#buy'); b['click']();",
        "document.querySelector('#buy')['cl' + 'ick']()",
        "const {click: c} = document.body; [0].forEach(c, document.body)",
        "document.body.cl\\u0069ck()",
        "document.body['\\x63lick']()",
        "el.dispatchEvent(new MouseEvent('click', {bubbles: true}))",
        "await fetch('/api/orders', {method: 'POST'})",
        "navigator.sendBeacon('/buy')",
        "const x = new XMLHttpRequest(); x.send()",
        "location.href = '/buy'",
        "location = '/buy'",
        "window.location.replace('/buy')",
        "document.body.innerHTML += '<img src=x onerror=buy()>'",
        "document.querySelector('a').href = 'javascript:buy()'",
        "document.body.onclick = () => 1",
        "document.querySelector('#name').value = 'x'",
        "window.__oak.click({ref: 'e1'}, 'left', 1)",
        "setTimeout('buy()', 0)",
        "eval('buy()')",
        "return `${document.forms[0].submit()}`",
        "buy()",
        "const code = 'buy()'; setTimeout(code, 0)",
        "window.setTimeout('buy()', 0)",
        "return document.title; document.body.hidden = true",
        "return document.querySelector('button').click()",
        "document.querySelector('#buy').remove()",
        "/* click */ document.forms[0]\n.submit /* x */ ()",
        "return 'unterminated",
    ])
    func scriptAsks(script: String) {
        #expect(!ScriptGuard.isReadOnly(script))
    }

    @Test(arguments: [
        "return document.title;",
        "return document.getElementById('otp').value;",
        "return document.querySelector('#rows')?.innerText;",
        "return window.innerWidth",
    ])
    func readingScriptStaysQuiet(script: String) {
        #expect(ScriptGuard.isReadOnly(script))
    }

    @Test func dynamicArgumentsAndRepeatedScriptsCannotActSilently() async throws {
        let app = try await makeApp("<p>Hi</p>")
        #expect(await verdict(app, "eval_js", ["script": "return document.title;", "args": "{}"]) != nil)
        #expect(await verdict(app, "wait_for", ["condition": ["js_true": "document.forms[0].submit()"]]) != nil)
        #expect(await verdict(app, "request_user_action", ["until": ["js_true": "document.forms[0].submit()"]]) != nil)
        #expect(await verdict(app, "wait_for", ["condition": ["js_true": "document.querySelector('#ready')"]]) == nil)
    }

    @Test func theAgentIsStoppedOnEveryRouteUntilTheUserApproves() async throws {
        let app = try await makeApp("<form onsubmit='event.preventDefault(); window.orders = (window.orders || 0) + 1'><input id=t aria-label=Name><button>Buy</button></form>")
        let field = try await ref(app, "#t")
        let submit = MockProvider.tool("type", ["ref": field, "text": "Ada", "submit": true])
        let mock = MockProvider(steps: [
            submit, MockProvider.tool("press_key", ["keys": "Enter"]),
            MockProvider.tool("eval_js", ["script": "document.forms[0].requestSubmit()"]),
            submit, MockProvider.tool("confirm_action", ["summary": "Buy it"]), submit, submit, MockProvider.answer("Done."),
        ])
        app.providerResolver = { mock }
        try await focus(app, "#t")
        app.session.start(prompt: "Buy it")
        for _ in 0..<200 where app.session.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(25)) }
        func orders() async throws -> Int {
            try await app.browser.webView.callAsyncJavaScript("return window.orders || 0;", arguments: [:], in: nil, contentWorld: .page) as? Int ?? -1
        }
        #expect(try await orders() == 0)
        app.session.answerConfirmation(true)
        await app.session.waitUntilFinished()
        #expect(try await orders() == 1, "one approval, one order")
    }
}
