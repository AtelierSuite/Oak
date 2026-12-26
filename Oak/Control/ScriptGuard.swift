import Foundation

/// Decides whether an `eval_js` script only reads or scrolls the page (#15). Anything it doesn't
/// recognise counts as acting, so the user is asked.
nonisolated enum ScriptGuard {
    enum Token: Equatable {
        case word(String), string(String), regex, punctuation(Character)
    }

    static func isReadOnly(_ script: String) -> Bool {
        guard let tokens = tokenize(script) else { return false }
        var declared: Set<String> = [], containers: Set<String> = []
        for (i, token) in tokens.enumerated() {
            guard case .word(let w) = token else { continue }
            if w == "function", case .word(let name)? = tokens[safe: i + 1] { declared.insert(name) }
            guard ["const", "let", "var"].contains(w), case .word(let name)? = tokens[safe: i + 1] else { continue }
            declared.insert(name)
            if tokens[safe: i + 2] == .punctuation("="),
               [.punctuation("{"), .punctuation("["), .word("new")].contains(tokens[safe: i + 3]) { containers.insert(name) }
        }

        for (i, token) in tokens.enumerated() {
            let before = i > 0 ? tokens[i - 1] : nil, after = tokens[safe: i + 1]
            switch token {
            case .string(let s):
                if s.lowercased().contains("javascript:") { return false }
                if before == .punctuation("["), after != .punctuation("]") || acting.contains(s) || s.hasPrefix("on") {
                    // `el["cl" + "ick"]`; a plain array of strings is fine.
                    if after == .punctuation("+") || after == .punctuation("]") { return false }
                }
            case .word(let w):
                if acting.contains(w) { return false }
                if w == "location", !readsLocation(tokens, at: i) { return false }
                if ["window", "document", "self"].contains(w), after == .punctuation("[") { return false }
            case .punctuation("("):
                guard isAllowedCall(tokens, at: i, declared: declared) else { return false }
            case .punctuation("="):
                guard isAllowedAssignment(tokens, at: i, containers: containers) else { return false }
            default: break
            }
        }
        return true
    }

    private static func isAllowedCall(_ t: [Token], at i: Int, declared: Set<String>) -> Bool {
        guard i > 0 else { return true }
        switch t[i - 1] {
        case .word(let name):
            if i > 1, t[i - 2] == .punctuation(".") { return methods.contains(name) }
            if i > 1, t[i - 2] == .word("function") { return true }
            if name == "setTimeout", case .string? = t[safe: i + 1] { return false }
            return keywords.contains(name) || functions.contains(name) || declared.contains(name)
        case .punctuation(let c): return !")].".contains(c)
        case .string, .regex: return false
        }
    }

    private static func isAllowedAssignment(_ t: [Token], at i: Int, containers: Set<String>) -> Bool {
        if case .punctuation(let next)? = t[safe: i + 1], "=>".contains(next) { return true }
        guard i > 0 else { return false }
        if case .punctuation(let c) = t[i - 1], "=!<>".contains(c) { return true }
        var end = i - 1
        while end > 0, case .punctuation(let c) = t[end], "+-*/%&|^?".contains(c) { end -= 1 }
        switch t[end] {
        case .word(let name):
            guard end > 1, t[end - 1] == .punctuation(".") else { return true }
            if case .word(let base) = t[end - 2], containers.contains(base), end < 3 || t[end - 3] != .punctuation(".") { return true }
            return !mutating.contains(name) && !name.hasPrefix("on")
        case .punctuation("]"):
            var depth = 0, open = end
            while open >= 0 {
                if t[open] == .punctuation("]") { depth += 1 }
                if t[open] == .punctuation("[") { depth -= 1; if depth == 0 { break } }
                open -= 1
            }
            guard open >= 0 else { return false }
            // `const [a, b] = …` declares; `counts[key] = …` is fine on the script's own object.
            guard open > 0, case .word(let base) = t[open - 1] else { return false }
            if ["const", "let", "var"].contains(base) { return true }
            return containers.contains(base) && (open < 2 || t[open - 2] != .punctuation("."))
        case .punctuation("}"): return true
        default: return false
        }
    }

    private static func readsLocation(_ t: [Token], at i: Int) -> Bool {
        guard t[safe: i + 1] == .punctuation("."), case .word(let part)? = t[safe: i + 2] else { return false }
        return ["href", "host", "hostname", "pathname", "search", "origin", "protocol", "hash", "port"].contains(part)
    }

    // MARK: Tokens

    /// Nil when the script can't be read reliably.
    static func tokenize(_ script: String) -> [Token]? {
        var out: [Token] = []
        let c = Array(script)
        var i = 0
        func isWord(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" || ch == "$" }
        while i < c.count {
            let ch = c[i]
            if ch.isWhitespace { i += 1; continue }
            if ch == "/", c[safe: i + 1] == "/" {
                while i < c.count, !c[i].isNewline { i += 1 }
            } else if ch == "/", c[safe: i + 1] == "*" {
                i += 2
                while i < c.count, !(c[i] == "*" && c[safe: i + 1] == "/") { i += 1 }
                guard i < c.count else { return nil }
                i += 2
            } else if ch == "/", startsRegex(after: out.last) {
                i += 1
                var inClass = false
                while i < c.count, c[i] != "/" || inClass {
                    if c[i].isNewline { return nil }
                    if c[i] == "[" { inClass = true } else if c[i] == "]" { inClass = false }
                    i += c[i] == "\\" ? 2 : 1
                }
                guard i < c.count else { return nil }
                i += 1
                while i < c.count, c[i].isLetter { i += 1 }
                out.append(.regex)
            } else if ch == "\"" || ch == "'" {
                var s = ""
                i += 1
                while i < c.count, c[i] != ch {
                    // An escape could spell out a name that would otherwise be recognised.
                    if c[i] == "\\" {
                        if let e = c[safe: i + 1], "xu".contains(e) { return nil }
                        i += 1
                    }
                    if i < c.count { s.append(c[i]) }
                    i += 1
                }
                guard i < c.count else { return nil }
                i += 1
                out.append(.string(s))
            } else if ch == "`" {
                // A tagged template is a call.
                switch out.last {
                case .word(let w)? where !keywords.contains(w): return nil
                case .punctuation(")")?, .punctuation("]")?: return nil
                default: break
                }
                var s = ""
                var inner: [Token] = []
                i += 1
                while i < c.count, c[i] != "`" {
                    if c[i] == "\\" { i += 2; continue }
                    guard c[i] == "$", c[safe: i + 1] == "{" else { s.append(c[i]); i += 1; continue }
                    var depth = 1
                    let start = i + 2
                    i = start
                    while i < c.count, depth > 0 {
                        if c[i] == "`" { return nil }
                        if c[i] == "{" { depth += 1 } else if c[i] == "}" { depth -= 1 }
                        i += 1
                    }
                    guard depth == 0, let code = tokenize(String(c[start..<(i - 1)])) else { return nil }
                    inner += [.punctuation("+"), .punctuation("(")] + code + [.punctuation(")")]
                }
                guard i < c.count else { return nil }
                i += 1
                out += [.string(s)] + inner
            } else if isWord(ch) {
                var s = ""
                while i < c.count, isWord(c[i]) { s.append(c[i]); i += 1 }
                out.append(.word(s))
            } else if ch == "\\" {
                return nil
            } else {
                out.append(.punctuation(ch))
                i += 1
            }
        }
        return out
    }

    private static func startsRegex(after token: Token?) -> Bool {
        switch token {
        case nil: true
        case .punctuation(let c): !")]}".contains(c)
        case .word(let w): keywords.contains(w)
        case .string, .regex: false
        }
    }

    // MARK: Names

    /// Names that act on the page or reach outside it, wherever they appear.
    private static let acting: Set<String> = [
        "click", "submit", "requestSubmit", "dispatchEvent", "fetch", "XMLHttpRequest", "sendBeacon", "WebSocket", "EventSource",
        "Worker", "SharedWorker", "serviceWorker", "open", "eval", "Function", "constructor", "prototype", "__proto__", "import",
        "call", "apply", "bind", "assign", "Reflect", "Proxy", "__oak", "webkit", "postMessage", "execCommand", "PaymentRequest",
        "credentials", "cookieStore", "history", "navigation", "defineProperty", "defineProperties", "with",
    ]

    private static let mutating: Set<String> = [
        "location", "href", "src", "srcdoc", "innerHTML", "outerHTML", "innerText", "outerText", "textContent", "nodeValue", "data",
        "value", "checked", "selected", "selectedIndex", "disabled", "action", "formAction", "method", "target", "hash", "search",
        "pathname", "host", "hostname", "port", "protocol", "cookie", "id", "className", "type", "title", "hidden", "label",
        "ariaLabel", "cssText", "designMode", "contentEditable", "htmlFor",
    ]

    private static let keywords: Set<String> = [
        "if", "for", "while", "switch", "catch", "return", "typeof", "function", "await", "async", "in", "of", "void", "do",
        "else", "case", "throw", "yield", "instanceof", "new", "delete",
    ]

    private static let functions: Set<String> = [
        "String", "Number", "Boolean", "Array", "Object", "Date", "RegExp", "Map", "Set", "WeakMap", "WeakSet", "Symbol", "BigInt",
        "Promise", "URL", "URLSearchParams", "Error", "TypeError", "parseInt", "parseFloat", "isNaN", "isFinite",
        "encodeURIComponent", "decodeURIComponent", "encodeURI", "decodeURI", "btoa", "atob", "getComputedStyle", "getSelection",
        "matchMedia", "setTimeout", "clearTimeout", "requestAnimationFrame", "structuredClone", "scrollTo", "scrollBy",
    ]

    private static let methods: Set<String> = functions.union([
        "querySelector", "querySelectorAll", "getElementById", "getElementsByClassName", "getElementsByTagName", "getElementsByName",
        "closest", "matches", "contains", "getAttribute", "getAttributeNames", "hasAttribute", "getBoundingClientRect", "getClientRects",
        "getPropertyValue", "elementFromPoint", "elementsFromPoint", "checkVisibility", "hasChildNodes", "compareDocumentPosition",
        "getRootNode", "item", "namedItem", "scrollIntoView", "evaluate", "iterateNext", "snapshotItem", "createTreeWalker", "nextNode",
        "map", "filter", "forEach", "reduce", "reduceRight", "some", "every", "find", "findIndex", "findLast", "findLastIndex", "flat",
        "flatMap", "slice", "splice", "concat", "join", "includes", "indexOf", "lastIndexOf", "push", "pop", "shift", "unshift", "sort",
        "reverse", "toSorted", "toReversed", "at", "fill", "keys", "values", "entries", "from", "of", "isArray", "fromEntries",
        "split", "trim", "trimStart", "trimEnd", "replace", "replaceAll", "match", "matchAll", "test", "exec", "search", "substring",
        "substr", "startsWith", "endsWith", "padStart", "padEnd", "repeat", "charAt", "charCodeAt", "codePointAt", "normalize",
        "toLowerCase", "toUpperCase", "localeCompare", "toString", "toLocaleString", "toFixed", "toISOString", "getTime", "getFullYear",
        "getMonth", "getDate", "getDay", "getHours", "getMinutes", "now", "parse", "stringify", "hasOwnProperty", "hasOwn", "get", "set",
        "has", "add", "getItem", "key", "max", "min", "round", "floor", "ceil", "abs", "sqrt", "pow", "random", "trunc", "isInteger",
        "then", "catch", "finally", "all", "allSettled", "resolve", "log", "warn", "error",
    ])
}
