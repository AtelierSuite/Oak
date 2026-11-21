import Foundation

/// Where an input action lands.
nonisolated enum Target: Sendable, Hashable {
    case ref(String)
    /// CSS px in the top-level viewport.
    case point(x: Double, y: Double)

    var jsValue: JSONValue {
        switch self {
        case .ref(let r): ["ref": .string(r)]
        case .point(let x, let y): ["x": .number(x), "y": .number(y)]
        }
    }

    /// The cross-origin frame a `f2:e5` ref is in (#52).
    var frameID: Int? {
        if case .ref(let r) = self { JSBridge.splitFrameRef(r)?.frame } else { nil }
    }

    var summary: String {
        switch self {
        case .ref(let r): r
        case .point(let x, let y): "(\(Int(x)), \(Int(y)))"
        }
    }
}

nonisolated enum MouseButton: String, Sendable, CaseIterable {
    case left, right, middle
}

/// A key with modifiers, parsed from strings like "Enter", "Shift+Tab", "Cmd+A".
nonisolated struct KeyCombo: Sendable, Hashable {
    var key: String
    var ctrl = false
    var alt = false
    var shift = false
    var meta = false

    static let namedKeys: [String: String] = [
        "enter": "Enter", "return": "Enter", "tab": "Tab", "escape": "Escape", "esc": "Escape",
        "backspace": "Backspace", "delete": "Delete", "space": "Space", "arrowup": "ArrowUp",
        "arrowdown": "ArrowDown", "arrowleft": "ArrowLeft", "arrowright": "ArrowRight", "up": "ArrowUp",
        "down": "ArrowDown", "left": "ArrowLeft", "right": "ArrowRight", "home": "Home", "end": "End",
        "pageup": "PageUp", "pagedown": "PageDown",
    ]

    init(key: String, ctrl: Bool = false, alt: Bool = false, shift: Bool = false, meta: Bool = false) {
        self.key = key
        self.ctrl = ctrl
        self.alt = alt
        self.shift = shift
        self.meta = meta
    }

    init?(parsing s: String) {
        let parts = s.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else {
            if s.hasSuffix("+") { self.init(key: "+"); return }
            return nil
        }
        var combo = KeyCombo(key: "")
        for m in parts.dropLast() {
            switch m.lowercased() {
            case "ctrl", "control": combo.ctrl = true
            case "alt", "option", "opt": combo.alt = true
            case "shift": combo.shift = true
            case "cmd", "command", "meta", "super": combo.meta = true
            default: return nil
            }
        }
        if let named = Self.namedKeys[last.lowercased()] {
            combo.key = named
        } else if last.count == 1 {
            combo.key = last
        } else if last.first == "F", Int(last.dropFirst()) != nil {
            combo.key = last
        } else {
            return nil
        }
        self = combo
    }

    var jsValue: JSONValue {
        ["key": .string(key), "ctrl": .bool(ctrl), "alt": .bool(alt), "shift": .bool(shift), "meta": .bool(meta)]
    }
}

/// What an action changed, returned to the agent after every page-acting tool (#5).
nonisolated struct ActionReport: Sendable, Equatable {
    var detail: String
    var urlChanged: Bool
    var newURL: String?
    var domChanged: Bool
    var dialog: String?
    var focused: String?
    var navigationError: String?
    /// Set when the page was still loading or changing when the settle wait gave up (#47).
    var stillBusy: String?
    /// Elements that appeared (+), changed (~) or disappeared (-), and text added (#49).
    /// Page-derived, so tools wrap it as page content.
    var changes: [String] = []
    /// What a field holds after type/select_option when that's worth telling (#50). Page-derived.
    var fieldNote: String?
    /// Advice for the agent, shown last.
    var hint: String?
    /// A popup opened or the tab closed during the action (#51).
    var tabChange: String?

    /// No URL or DOM change and no dialog: feeds the router's no-progress signal (#9).
    var hadNoEffect: Bool { !urlChanged && !domChanged && dialog == nil }

    var text: String {
        var lines = [detail]
        if urlChanged, let newURL { lines.append("URL changed to \(newURL)") }
        if let tabChange { lines.append(tabChange) }
        if let navigationError { lines.append("Navigation: \(navigationError)") }
        if let dialog { lines.append("Dialog opened: \(dialog). Answer it with the dialog tool.") }
        if !urlChanged && dialog == nil { lines.append(domChanged ? "Page content changed." : "No visible change.") }
        if let focused { lines.append("Focused: \(focused)") }
        if let stillBusy { lines.append("The page was still busy after the wait (\(stillBusy)); it may change further.") }
        if let hint { lines.append(hint) }
        return lines.joined(separator: "\n")
    }
}

nonisolated enum InputError: Error, LocalizedError, Equatable {
    case failed(String)

    var errorDescription: String? {
        switch self { case .failed(let m): m }
    }
}

/// Clicks, types, presses keys, scrolls, hovers and selects (#5).
@MainActor
protocol InputDriver: AnyObject {
    func click(_ target: Target, button: MouseButton, clickCount: Int) async throws -> ActionReport
    func type(_ text: String, into target: Target?, clearFirst: Bool) async throws -> ActionReport
    func press(_ keys: KeyCombo) async throws -> ActionReport
    func scroll(_ target: Target?, dx: Double, dy: Double) async throws -> ActionReport
    func hover(_ target: Target) async throws -> ActionReport
    func select(_ target: Target, option: String) async throws -> ActionReport
}

extension InputDriver {
    func click(_ target: Target) async throws -> ActionReport {
        try await click(target, button: .left, clickCount: 1)
    }
}

/// The JavaScript implementation: the only public option on iOS, and the macOS fallback.
///
/// Limitation: these events are `isTrusted == false`. Typing via `execCommand('insertText')`
/// does produce trusted `beforeinput`/`input` events. If an action has no effect on a site,
/// the agent should hand control to the user (#10).
@MainActor
class JSInputDriver: InputDriver {
    unowned let engine: BrowserEngine

    init(engine: BrowserEngine) {
        self.engine = engine
    }

    // MARK: InputDriver

    func click(_ target: Target, button: MouseButton = .left, clickCount: Int = 1) async throws -> ActionReport {
        var report = try await perform("Clicked \(target.summary)", frame: target.frameID) {
            try await self.helper("click", [target.jsValue, .string(button.rawValue), .number(Double(clickCount))])
        }
        if report.hadNoEffect { report.hint = Self.untrustedClickHint }
        return report
    }

    static let untrustedClickHint = "This click was simulated with JavaScript, which some pages ignore. If trying again "
        + "(or pressing Enter on it) doesn't work, use request_user_action to have the user tap it."

    func type(_ text: String, into target: Target?, clearFirst: Bool) async throws -> ActionReport {
        var ref: JSONValue = .null
        if let target {
            guard case .ref(let r) = target else {
                // Typing at a point: click to focus first.
                _ = try await click(target)
                return try await self.type(text, into: nil, clearFirst: clearFirst)
            }
            ref = .string(r)
        }
        let report = try await perform("Typed \(text.count) characters", frame: target?.frameID) {
            try await self.helper("type", [ref, .string(text), .bool(clearFirst)])
        }
        return await checkTyped(text, ref: target.flatMap { if case .ref(let r) = $0 { r } else { nil } },
                                clearFirst: clearFirst, report: report)
    }

    /// Reads the field back after typing and notes when it doesn't hold what was typed (#50).
    func checkTyped(_ text: String, ref: String?, clearFirst: Bool, report: ActionReport) async -> ActionReport {
        guard !report.urlChanged, report.dialog == nil, !text.contains("\n"), text.count <= 500,
              let v = try? await engine.bridge.callHelper("fieldValue", [ref.map(JSONValue.string) ?? .null], timeout: 3),
              v["ok"]?.boolValue == true else { return report }
        var report = report
        if v["secret"]?.boolValue == true {
            if let n = v["length"]?.intValue, clearFirst, n != text.count {
                report.fieldNote = "The field holds \(n) characters, not the \(text.count) typed."
            }
        } else if let actual = v["value"]?.stringValue {
            report.fieldNote = Self.typedValueNote(typed: text, actual: actual, clearFirst: clearFirst)
        }
        return report
    }

    nonisolated static func typedValueNote(typed: String, actual: String, clearFirst: Bool) -> String? {
        func held(_ a: String, _ t: String) -> Bool { clearFirst ? a == t : a.hasSuffix(t) }
        if held(actual, typed) { return nil }
        func alnum(_ s: String) -> String { String(s.filter { $0.isLetter || $0.isNumber }) }
        let shown = JSONValue.string(JSBridge.truncate(actual, limit: 200)).jsonString
        if !alnum(typed).isEmpty, held(alnum(actual), alnum(typed)) {
            return "The page reformatted the field to \(shown)."
        }
        return "The field now contains \(shown), not what was typed; the page changed or rejected some of it."
    }

    func press(_ keys: KeyCombo) async throws -> ActionReport {
        try await perform("Pressed \(Self.describe(keys))") {
            try await self.helper("press", [keys.jsValue])
        }
    }

    func scroll(_ target: Target?, dx: Double, dy: Double) async throws -> ActionReport {
        var ref: JSONValue = .null
        if case .ref(let r) = target { ref = .string(r) }
        if case .point = target {
            // Scroll the element under the point.
            let p = try await prepare(target!)
            ref = p["target"]?["ref"] ?? .null
        }
        return try await perform("Scrolled by (\(Int(dx)), \(Int(dy)))", frame: target?.frameID) {
            let r = try await self.helper("scroll", [ref, .number(dx), .number(dy)])
            if r["moved"]?.boolValue == false { return ["ok": true, "note": "Already at the scroll limit."] }
            return r
        }
    }

    func hover(_ target: Target) async throws -> ActionReport {
        try await perform("Hovered \(target.summary)", frame: target.frameID) {
            try await self.helper("hover", [target.jsValue])
        }
    }

    func select(_ target: Target, option: String) async throws -> ActionReport {
        guard case .ref(let ref) = target else {
            throw InputError.failed("select_option needs the ref of a <select> element")
        }
        var report = try await perform("Selected \(JSONValue.string(option).jsonString) in \(ref)", frame: target.frameID) {
            try await self.helper("selectOption", [.string(ref), .string(option)])
        }
        if let v = try? await engine.bridge.callHelper("fieldValue", [.string(ref)], timeout: 3),
           v["kind"]?.stringValue == "select", let label = v["label"]?.stringValue {
            let want = option.trimmingCharacters(in: .whitespaces).lowercased()
            let held = v["value"]?.stringValue == option || label.lowercased().contains(want)
            report.fieldNote = held ? "Now selected: \(JSONValue.string(label).jsonString)."
                : "The page changed the selection to \(JSONValue.string(label).jsonString)."
        }
        return report
    }

    // MARK: Shared plumbing

    /// Resolves a target, scrolls it into view and checks it isn't covered.
    func prepare(_ target: Target) async throws -> JSONValue {
        let p = try await engine.bridge.callHelper("prepare", [target.jsValue])
        if p["ok"]?.boolValue != true {
            throw InputError.failed(p["error"]?.stringValue ?? "Could not resolve \(target.summary)")
        }
        return p
    }

    func helper(_ name: String, _ args: [JSONValue]) async throws -> JSONValue {
        let r = try await engine.bridge.callHelper(name, args)
        if r["ok"]?.boolValue == false {
            throw InputError.failed(r["error"]?.stringValue ?? "\(name) failed")
        }
        return r
    }

    /// Runs an action, waits for the page to settle and reports what changed.
    func perform(_ detail: String, frame: Int? = nil, _ action: @escaping () async throws -> JSONValue) async throws -> ActionReport {
        let before = try? await engine.bridge.callHelper("pageState", [], timeout: 3)
        _ = try? await engine.bridge.callHelper("markChanges", [], timeout: 3)
        // Actions inside a cross-origin frame (#52) also compare that frame's state.
        let frameBefore = frame == nil ? nil : try? await engine.bridge.callHelper("pageState", [], frame: frame, timeout: 3)
        if frame != nil { _ = try? await engine.bridge.callHelper("markChanges", [], frame: frame, timeout: 3) }
        let counter = engine.events.counter
        let tabBefore = engine.webView
        let tabCount = engine.tabs.count
        let stream = engine.events.stream()
        var result: JSONValue = .null
        do {
            result = try await action()
        } catch JSBridgeError.dialogOpened {
            // The action opened a modal dialog; that is its effect.
        }
        let refs = (try? await engine.bridge.callHelper("takeReresolved", [], timeout: 3))?.arrayValue?.compactMap(\.stringValue) ?? []
        let navError = await settle(stream: stream, counterBefore: counter)
        let busy = engine.pendingDialog == nil ? await waitForQuiet(since: before) : nil

        var report = ActionReport(detail: detail, urlChanged: false, newURL: nil, domChanged: false,
                                  dialog: engine.pendingDialog?.summary, focused: nil, navigationError: navError,
                                  stillBusy: busy)
        if engine.webView !== tabBefore {
            let id = engine.tabID(engine.webView)
            report.tabChange = engine.tabs.count > tabCount
                ? "A popup opened as tab t\(id) and is now active (switch_tab to go back)."
                : "The tab closed itself; now on t\(id)."
        }
        if !refs.isEmpty {
            report.detail += " (\(refs.joined(separator: ", ")) re-found after the page re-rendered \(refs.count == 1 ? "it" : "them"))"
        }
        if let note = result["note"]?.stringValue { report.detail += ". " + note }
        if let effect = result["effect"]?.stringValue { report.detail += " (\(effect))" }
        if let method = result["method"]?.stringValue, method != "insertText" { report.detail += " via \(method)" }
        if report.dialog == nil, let after = try? await engine.bridge.callHelper("pageState", [], timeout: 3) {
            let beforeURL = before?["url"]?.stringValue
            let afterURL = after["url"]?.stringValue
            report.urlChanged = beforeURL != nil && afterURL != beforeURL
            report.newURL = afterURL
            report.domChanged = before?["sig"] != after["sig"]
            if let f = after["focused"], f != .null {
                report.focused = Self.describe(element: f)
            }
            if report.domChanged, before?["origin"] == after["origin"],
               let lines = try? await engine.bridge.callHelper("changes", [.number(Double(Self.maxChangeLines))], timeout: 3) {
                report.changes = lines.arrayValue?.compactMap(\.stringValue) ?? []
            }
            if let frame, let fb = frameBefore,
               let fa = try? await engine.bridge.callHelper("pageState", [], frame: frame, timeout: 3), fb["sig"] != fa["sig"] {
                report.domChanged = true
                if fb["origin"] == fa["origin"],
                   let lines = try? await engine.bridge.callHelper("changes", [.number(Double(Self.maxChangeLines))], frame: frame, timeout: 3) {
                    report.changes += (lines.arrayValue?.compactMap(\.stringValue) ?? [])
                        .map { $0.replacingOccurrences(of: "[e", with: "[f\(frame):e") }
                }
            }
        } else if report.dialog == nil {
            report.urlChanged = engine.url?.absoluteString != before?["url"]?.stringValue
            report.newURL = engine.url?.absoluteString
        }
        return report
    }

    static let maxChangeLines = 20
    static let quietIdleMs = 300.0
    static let quietMaxMs = 3000.0

    /// Waits until requests started by the action finish and the DOM stops changing (#47).
    /// Returns what was still going on if the wait hit its cap.
    private func waitForQuiet(since before: JSONValue?) async -> String? {
        let args: [JSONValue] = [before?["t"] ?? .null, before?["origin"] ?? .null,
                                 .number(Self.quietIdleMs), .number(Self.quietMaxMs)]
        guard let r = try? await engine.bridge.callHelper("quiet", args, timeout: Self.quietMaxMs / 1000 + 2),
              r["quiet"]?.boolValue == false else { return nil }
        var parts: [String] = []
        if let n = r["requests"]?.intValue, n > 0 { parts.append(n == 1 ? "1 network request pending" : "\(n) network requests pending") }
        if r["busy"]?.boolValue == true { parts.append("a loading indicator is showing") }
        if r["changing"]?.boolValue == true { parts.append("content still changing") }
        return parts.isEmpty ? "still loading" : parts.joined(separator: ", ")
    }

    /// Waits for a "settle": no navigation started within 300 ms, or the navigation finished.
    private func settle(stream: AsyncStream<NavigationEvent>, counterBefore: Int) async -> String? {
        let started = engine.events.counter != counterBefore || engine.isLoading
        let deadline: Duration = started ? .seconds(10) : .milliseconds(300)
        let outcome: NavigationEvent? = await withTaskGroup(of: NavigationEvent?.self) { group in
            group.addTask {
                for await e in stream {
                    switch e {
                    case .started, .committed: continue
                    case .finished, .failed, .blocked, .downloadBlocked: return e
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        // If a navigation started late in the window, give it time to finish.
        if outcome == nil, engine.isLoading {
            _ = await engine.waitFor([.navigationFinished], timeout: 10)
        } else {
            try? await Task.sleep(for: .milliseconds(80)) // let the DOM update
        }
        switch outcome {
        case .failed(_, let m): return m
        case .blocked(_, let reason): return "blocked: \(reason)"
        case .downloadBlocked: return "download blocked"
        default: return nil
        }
    }

    static func describe(element f: JSONValue) -> String {
        let ref = f["ref"]?.stringValue ?? "?"
        let role = f["role"]?.stringValue ?? f["tag"]?.stringValue ?? "element"
        let name = f["name"]?.stringValue ?? ""
        return "[\(ref)] \(role)" + (name.isEmpty ? "" : " \(JSONValue.string(name).jsonString)")
    }

    static func describe(_ k: KeyCombo) -> String {
        var parts: [String] = []
        if k.ctrl { parts.append("Ctrl") }
        if k.alt { parts.append("Alt") }
        if k.shift { parts.append("Shift") }
        if k.meta { parts.append("Cmd") }
        parts.append(k.key)
        return parts.joined(separator: "+")
    }
}
