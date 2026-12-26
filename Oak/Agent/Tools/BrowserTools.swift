import Foundation

/// The browser tools (#4, #5, #7). Every tool returns compact text; page-acting tools append
/// the action diff from #5, and page-derived text is wrapped in `<page_content>` (#15).
@MainActor
enum BrowserTools {
    static let readTextDefault = 4000
    static let readTextMax = 12000

    static func all() -> [any AgentTool] {
        [navigate, goBack, goForward, reload, listTabs, switchTab, closeTab, snapshot, find, extract, screenshot, readText,
         click, type, pressKey, scroll, hover, selectOption, evalJS, waitFor, dialog]
    }

    // MARK: Helpers

    private static func browser(_ c: ToolContext) throws -> BrowserEngine {
        guard let b = c.app?.browser else { throw InputError.failed("The browser is not available") }
        return b
    }

    private static let targetProps: [JSONSchema.Property] = [
        .init("ref", .string(description: "Element ref from the latest snapshot, e.g. e12"), required: false),
        .init("x", .number(description: "X in screenshot pixels (if no ref)"), required: false),
        .init("y", .number(description: "Y in screenshot pixels (if no ref)"), required: false),
    ]

    /// Reads `ref` or `x,y`. Coordinates are in the pixel space of the most recent screenshot
    /// and are converted to CSS px with its scale factor (#4).
    static func target(_ input: JSONValue, _ b: BrowserEngine, required: Bool = true) throws -> Target? {
        if let ref = input.string("ref"), !ref.isEmpty { return .ref(ref) }
        if let x = input.double("x"), let y = input.double("y") {
            let scale = b.observer.lastScreenshot?.cssPerPixel ?? 1
            return .point(x: x * scale, y: y * scale)
        }
        if required { throw InputError.failed("Pass a ref (from snapshot) or x and y (from screenshot)") }
        return nil
    }

    private static func report(_ r: ActionReport, _ b: BrowserEngine) -> ToolResult {
        var text = r.text
        let source = b.url?.absoluteString ?? ""
        if let note = r.fieldNote { text += "\n" + pageContent(note, source: source) }
        if !r.changes.isEmpty {
            text += "\nChanges:\n" + pageContent(r.changes.joined(separator: "\n"), source: source)
        }
        var result = ToolResult.text(text)
        result.noEffect = r.hadNoEffect
        return result
    }

    private static func defaultSnapshotMode(_ c: ToolContext) -> PageSnapshot.Mode {
        c.app?.session.activeCapabilities?.prefersCompactSnapshots == true ? .compact : .full
    }

    /// Appends a snapshot of the newly loaded/active page so the agent doesn't need an extra turn.
    private static func withSnapshot(_ header: String, _ b: BrowserEngine, _ c: ToolContext) async -> ToolResult {
        if let snap = try? await b.observer.snapshot(mode: defaultSnapshotMode(c), textOnly: true) {
            return .text(header + "\n" + pageContent(snap.text, source: snap.url))
        }
        return .text(header)
    }

    // MARK: Navigation

    static let navigate = ClosureTool(ToolSpec(
        name: "navigate",
        description: "Load a URL in the browser and return its snapshot. Adds https:// when there is no scheme.",
        inputSchema: .object(properties: [
            .init("url", .string(description: "URL or domain")),
            .init("new_tab", .boolean(description: "Open it in a new tab (default false)"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        if input.bool("new_tab") == true, b.openTab() == nil {
            return .error("Can't open more than \(BrowserEngine.maxTabs) tabs; close one first")
        }
        let before = b.url?.absoluteString
        do {
            let url = try await b.navigate(to: try input.requiredString("url"))
            let header = "Loaded \(url.absoluteString)\nTitle: \(b.title)" + (before == url.absoluteString ? "\n(Same URL as before.)" : "")
            return await withSnapshot(header, b, c)
        } catch BrowserError.navigationTimeout(let u) {
            return await withSnapshot("Still loading \(u.absoluteString) after 15s.", b, c)
        }
    }

    static let goBack = ClosureTool(ToolSpec(name: "go_back", description: "Go back in history and return the page snapshot.", requiresPageLock: true)) { _, c in
        let b = try browser(c)
        guard b.canGoBack else { return .error("There is no previous page") }
        if let reason = await b.goBack() { return .error(reason) }
        return await withSnapshot("Now at \(b.url?.absoluteString ?? "")\nTitle: \(b.title)", b, c)
    }

    static let goForward = ClosureTool(ToolSpec(name: "go_forward", description: "Go forward in history and return the page snapshot.", requiresPageLock: true)) { _, c in
        let b = try browser(c)
        guard b.canGoForward else { return .error("There is no next page") }
        if let reason = await b.goForward() { return .error(reason) }
        return await withSnapshot("Now at \(b.url?.absoluteString ?? "")\nTitle: \(b.title)", b, c)
    }

    static let reload = ClosureTool(ToolSpec(name: "reload", description: "Reload the page and return its snapshot.", requiresPageLock: true)) { _, c in
        let b = try browser(c)
        if let reason = await b.reload() { return .error(reason) }
        return await withSnapshot("Reloaded \(b.url?.absoluteString ?? "")", b, c)
    }

    // MARK: Tabs (#51)

    static func tabList(_ b: BrowserEngine) -> String {
        b.tabInfos.map { t in
            var line = "[t\(t.id)] \(JSONValue.string(JSBridge.truncate(t.title, limit: 80)).jsonString) \(t.url)"
            if let o = t.openerID { line += " (opened by t\(o))" }
            if t.isActive { line += " (active)" }
            return line
        }.joined(separator: "\n")
    }

    static let listTabs = ClosureTool(ToolSpec(
        name: "list_tabs",
        description: "List open tabs. Pages can open popups (sign-in windows, links that open a new tab) as tabs.",
        requiresPageLock: false)) { _, c in
        let b = try browser(c)
        return .text(pageContent(tabList(b), source: b.url?.absoluteString ?? ""))
    }

    static let switchTab = ClosureTool(ToolSpec(
        name: "switch_tab",
        description: "Make a tab active and return its snapshot; every other tool then acts on it.",
        inputSchema: .object(properties: [.init("tab", .string(description: "Tab id from list_tabs, e.g. t2"))]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        guard let id = Self.tabNumber(try input.requiredString("tab")), b.activateTab(id: id) else {
            return .error("No such tab. Open tabs:\n" + tabList(b))
        }
        return await withSnapshot("Now on t\(id): \(b.url?.absoluteString ?? "")\nTitle: \(b.title)", b, c)
    }

    static let closeTab = ClosureTool(ToolSpec(
        name: "close_tab",
        description: "Close a tab (default: the active one). The last tab can't be closed.",
        inputSchema: .object(properties: [.init("tab", .string(description: "Tab id, e.g. t2"), required: false)]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        let id = input.string("tab").flatMap(Self.tabNumber) ?? b.tabID(b.webView)
        guard b.closeTab(id: id) else { return .error("Can't close that tab. Open tabs:\n" + tabList(b)) }
        return .text("Closed t\(id). Now on t\(b.tabID(b.webView)): \(b.url?.absoluteString ?? "")")
    }

    static func tabNumber(_ s: String) -> Int? {
        Int(s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "t", with: ""))
    }

    // MARK: Observation

    static let find = ClosureTool(ToolSpec(
        name: "find",
        description: "Find controls and headings across the page, including offscreen. Filters combine and ignore case.",
        inputSchema: .object(properties: [
            .init("text", .string(description: "Part of the label or displayed value"), required: false),
            .init("role", .string(description: "Exact role, e.g. button or link"), required: false),
            .init("name", .string(description: "Part of the accessible name"), required: false),
            .init("limit", .integer(description: "Maximum matches (default 10)", minimum: 1, maximum: 30), required: false),
        ]), requiresPageLock: false)) { input, c in
        let b = try browser(c)
        var filters: [String: JSONValue] = [:]
        for key in ["text", "role", "name"] {
            if let value = input.string(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                filters[key] = .string(value)
            }
        }
        guard !filters.isEmpty else { return .error("Specify text, role or name.") }
        let matches = try await b.observer.find(filters: filters, limit: input.int("limit") ?? 10)
        return .text(pageContent(matches, source: b.url?.absoluteString ?? ""))
    }

    static let snapshot = ClosureTool(ToolSpec(
        name: "snapshot",
        description: "List the page's interactive elements and headings with refs (e.g. [e12] button \"Sign in\"). Use refs with click/type. compact = viewport only; full = whole page.",
        inputSchema: .object(properties: [
            .init("mode", .string(description: "compact (viewport) or full (whole page)", enumValues: ["compact", "full"]), required: false),
        ]),
        requiresPageLock: false)) { input, c in
        let b = try browser(c)
        let mode = input.string("mode").flatMap(PageSnapshot.Mode.init(rawValue:)) ?? defaultSnapshotMode(c)
        let snap = try await b.observer.snapshot(mode: mode, textOnly: true)
        return .text(pageContent(snap.text, source: snap.url))
    }

    static let screenshot = ClosureTool(ToolSpec(
        name: "screenshot",
        description: "Take a screenshot of the visible viewport. Use only when layout or visuals matter; prefer snapshot.",
        requiresPageLock: false)) { _, c in
        let b = try browser(c)
        let shot = try await b.observer.screenshot()
        return ToolResult(callID: "", content: [
            .image(shot.png),
            .text("Screenshot \(Int(shot.pixelSize.width))x\(Int(shot.pixelSize.height)) px of \(b.url?.absoluteString ?? ""). Coordinates for click/hover are in these pixels."),
        ])
    }

    static let extract = ClosureTool(ToolSpec(
        name: "extract",
        description: "Read table rows, repeated items or links as JSON. Use next_offset for more rows.",
        inputSchema: .object(properties: [
            .init("kind", .string(enumValues: ["table", "list", "links"])),
            .init("ref", .string(description: "Container ref from find or snapshot. Omit to search the page."), required: false),
            .init("offset", .integer(description: "Rows to skip", minimum: 0), required: false),
            .init("limit", .integer(description: "Row count (default 20)", minimum: 1, maximum: 50), required: false),
        ]), requiresPageLock: false)) { input, c in
        let b = try browser(c)
        guard b.pendingDialog == nil else { return .error("Blocked by a pending dialog. Use the dialog tool.") }
        let rows = try await b.bridge.callHelper("extract", [
            input["ref"] ?? .null, .string(try input.requiredString("kind")),
            .number(Double(input.int("offset") ?? 0)), .number(Double(input.int("limit") ?? 20))
        ])
        let wrapped = pageContent(rows.jsonString, source: b.url?.absoluteString ?? "")
        return .text(Redactor.redactTokens(wrapped).0)
    }

    static let readText = ClosureTool(ToolSpec(
        name: "read_text",
        description: "Read the visible text of the page (main content) or of one element.",
        inputSchema: .object(properties: [
            .init("ref", .string(description: "Element ref; omit for the page"), required: false),
            .init("max_chars", .integer(description: "Maximum characters (default 4000)", minimum: 100, maximum: readTextMax), required: false),
        ]),
        requiresPageLock: false)) { input, c in
        let b = try browser(c)
        let maxChars = min(input.int("max_chars") ?? readTextDefault, readTextMax)
        let r = try await b.observer.readText(ref: input.string("ref"), maxChars: maxChars)
        let text = r.text + (r.truncated ? "\n…[truncated; pass a larger max_chars or a ref]" : "")
        return .text(pageContent(text, source: b.url?.absoluteString ?? ""))
    }

    // MARK: Input

    static let click = ClosureTool(ToolSpec(
        name: "click",
        description: "Click an element by ref, or a point in screenshot pixels.",
        inputSchema: .object(properties: targetProps + [
            .init("button", .string(description: nil, enumValues: ["left", "right", "middle"]), required: false),
            .init("click_count", .integer(description: "2 for a double click", minimum: 1, maximum: 3), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        let t = try target(input, b)!
        let button = input.string("button").flatMap(MouseButton.init(rawValue:)) ?? .left
        return report(try await b.input.click(t, button: button, clickCount: input.int("click_count") ?? 1), b)
    }

    static let type = ClosureTool(ToolSpec(
        name: "type",
        description: "Type text into an input (by ref or point), or into the focused element. Pass submit=true to press Enter right after. Never use for passwords or codes; use request_secret.",
        inputSchema: .object(properties: targetProps + [
            .init("text", .string()),
            .init("clear_first", .boolean(description: "Replace existing text (default true)"), required: false),
            .init("submit", .boolean(description: "Press Enter after typing to submit the form or search (default false)"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        let t = try target(input, b, required: false)
        return report(try await b.input.type(try input.requiredString("text"), into: t,
                                             clearFirst: input.bool("clear_first") ?? true,
                                             submit: input.bool("submit") ?? false), b)
    }

    static let pressKey = ClosureTool(ToolSpec(
        name: "press_key",
        description: "Press a key or combination in the focused element: Enter, Tab, Escape, Backspace, ArrowDown, Shift+Tab, Cmd+A…",
        inputSchema: .object(properties: [.init("keys", .string(description: "e.g. Enter or Cmd+A"))]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        let keys = try input.requiredString("keys")
        guard let combo = KeyCombo(parsing: keys) else { throw InputError.failed("Unknown key combination '\(keys)'") }
        return report(try await b.input.press(combo), b)
    }

    static let scroll = ClosureTool(ToolSpec(
        name: "scroll",
        description: "Scroll the page, or the scrollable area containing an element, by dx/dy CSS pixels (positive dy scrolls down).",
        inputSchema: .object(properties: targetProps + [
            .init("dx", .number(), required: false),
            .init("dy", .number(description: "e.g. 600 to scroll down about one screen"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        let t = try target(input, b, required: false)
        return report(try await b.input.scroll(t, dx: input.double("dx") ?? 0, dy: input.double("dy") ?? 600), b)
    }

    static let hover = ClosureTool(ToolSpec(
        name: "hover",
        description: "Move the pointer over an element (opens hover menus).",
        inputSchema: .object(properties: targetProps),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        return report(try await b.input.hover(try target(input, b)!), b)
    }

    static let selectOption = ClosureTool(ToolSpec(
        name: "select_option",
        description: "Choose an option in a <select> by its value or visible label.",
        inputSchema: .object(properties: [.init("ref", .string()), .init("option", .string())]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        return report(try await b.input.select(.ref(try input.requiredString("ref")), option: try input.requiredString("option")), b)
    }

    // MARK: JS, waiting, dialogs

    static let evalJS = ClosureTool(ToolSpec(
        name: "eval_js",
        description: "Run JavaScript as the body of an async function in an isolated world (shares the DOM, not page globals). `args` become local variables. Return a JSON-serializable value. For reading and scrolling only: scripts that click, submit, send requests or change the page need confirm_action, so use the action tools for those.",
        inputSchema: .object(properties: [
            .init("script", .string(description: "Function body, e.g. return document.title;")),
            .init("args", .string(description: "Optional JSON object whose keys become local variables, e.g. {\"q\": \"shoes\"}"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        let b = try browser(c)
        var args: [String: JSONValue] = [:]
        if let raw = input.string("args"), !raw.isEmpty {
            guard let parsed = (try? JSONValue.parse(raw))?.objectValue else {
                throw InputError.failed("args must be a JSON object")
            }
            args = parsed
        }
        // Reserved names used by the bridge.
        args["fn"] = nil
        let value = try await b.bridge.evaluate(try input.requiredString("script"), args: args)
        // Never hand tokens to the model (#15).
        let (text, redacted) = Redactor.redactTokens(JSBridge.truncatedJSON(value))
        let note = redacted ? "\n(Token-like values were redacted.)" : ""
        return .text(pageContent(text, source: b.url?.absoluteString ?? "") + note)
    }

    static let waitFor = ClosureTool(ToolSpec(
        name: "wait_for",
        description: "Wait until a condition holds (checked on navigation and every 500 ms).",
        inputSchema: .object(properties: [
            .init("condition", WaitCondition.schema),
            .init("timeout_s", .integer(minimum: 1, maximum: 60), required: false),
        ]),
        requiresPageLock: false)) { input, c in
        let b = try browser(c)
        let conditions = WaitCondition.parse(input["condition"])
        guard !conditions.isEmpty else { throw InputError.failed("Give at least one condition") }
        let timeout = Double(min(input.int("timeout_s") ?? 10, 60))
        switch await b.waitFor(conditions, timeout: timeout) {
        case .matched(let cond): return .text("Condition met: \(cond.summary)\nURL: \(b.url?.absoluteString ?? "")")
        case .timedOut: return .error("Timed out after \(Int(timeout))s waiting for \(conditions.map(\.summary).joined(separator: " or "))")
        }
    }

    static let dialog = ClosureTool(ToolSpec(
        name: "dialog",
        description: "Answer the pending JavaScript dialog (alert/confirm/prompt).",
        inputSchema: .object(properties: [
            .init("action", .string(description: nil, enumValues: ["accept", "dismiss"])),
            .init("text", .string(description: "Text for a prompt dialog"), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        try await answerDialog(input, c)
    }

    private static func answerDialog(_ input: JSONValue, _ c: ToolContext) async throws -> ToolResult {
        let b = try browser(c)
        guard let d = b.pendingDialog else { return .error("There is no pending dialog") }
        let action = input.string("action") ?? "dismiss"
        try b.resolveDialog(accept: action == "accept", text: input.string("text"))
        try? await Task.sleep(for: .milliseconds(300))
        let url = b.url?.absoluteString ?? ""
        return .text("Answered \(d.kind.rawValue) dialog (\(action)). URL: \(url)")
    }
}
