import Foundation

nonisolated enum ScriptGuard {
    private static let reads: Set<String> = [
        "document.title", "document.URL", "document.readyState", "document.body.innerText",
        "document.documentElement.lang", "location.href", "location.hostname", "location.pathname",
        "window.innerWidth", "window.innerHeight", "window.scrollX", "window.scrollY", "document.body.scrollHeight",
    ]

    static func isReadOnly(_ script: String) -> Bool {
        var body = script.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.last == ";" { body.removeLast() }
        guard body.hasPrefix("return ") else { return false }
        return isReadExpression(String(body.dropFirst(7)))
    }

    static func isReadExpression(_ expression: String) -> Bool {
        reads.contains(expression) ||
        expression.wholeMatch(of: /document\.(?:querySelector|getElementById)\((?:'[^'\\\r\n]*'|"[^"\\\r\n]*")\)(?:\??\.(?:innerText|textContent|value|checked|disabled))?/.matchingSemantics(.unicodeScalar)) != nil
    }
}
