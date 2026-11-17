import Foundation

/// Navigation events recorded by `BrowserEngine`'s `WKNavigationDelegate`.
nonisolated enum NavigationEvent: Sendable, Equatable {
    case started(URL?)
    case committed(URL?)
    case finished(URL?)
    case failed(URL?, String)
    case blocked(URL?, String)
    case downloadBlocked(URL?)
}

/// A small multi-subscriber broadcaster for navigation events.
@MainActor
final class NavigationEventHub {
    private var continuations: [UUID: AsyncStream<NavigationEvent>.Continuation] = [:]
    private(set) var counter = 0
    private(set) var lastEvent: NavigationEvent?

    func publish(_ event: NavigationEvent) {
        counter += 1
        lastEvent = event
        for c in continuations.values { c.yield(event) }
    }

    /// A stream of events published after this call.
    func stream() -> AsyncStream<NavigationEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<NavigationEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }
}

/// Conditions for `BrowserEngine.waitFor` and handoffs (#10).
nonisolated enum WaitCondition: Sendable, Hashable {
    case selectorExists(String)
    case selectorGone(String)
    case urlMatches(String)
    case textAppears(String)
    /// A JS expression evaluated in the oak world.
    case jsTrue(String)
    case navigationFinished

    var jsKind: String? {
        switch self {
        case .selectorExists: "selectorExists"
        case .selectorGone: "selectorGone"
        case .urlMatches: "urlMatches"
        case .textAppears: "textAppears"
        case .jsTrue: "jsTrue"
        case .navigationFinished: nil
        }
    }

    var value: String {
        switch self {
        case .selectorExists(let v), .selectorGone(let v), .urlMatches(let v),
             .textAppears(let v), .jsTrue(let v): v
        case .navigationFinished: ""
        }
    }

    var summary: String {
        switch self {
        case .navigationFinished: "navigation_finished"
        default: "\(jsKind ?? "")=\(value)"
        }
    }

    /// Parses the `until`/`condition` object used by tools:
    /// `{selector_exists, selector_gone, url_matches, text_appears, js_true, navigation_finished}`.
    static func parse(_ value: JSONValue?) -> [WaitCondition] {
        guard let o = value?.objectValue else { return [] }
        var out: [WaitCondition] = []
        if let v = o["selector_exists"]?.stringValue { out.append(.selectorExists(v)) }
        if let v = o["selector_gone"]?.stringValue { out.append(.selectorGone(v)) }
        if let v = o["url_matches"]?.stringValue { out.append(.urlMatches(v)) }
        if let v = o["text_appears"]?.stringValue { out.append(.textAppears(v)) }
        if let v = o["js_true"]?.stringValue { out.append(.jsTrue(v)) }
        if o["navigation_finished"]?.boolValue == true { out.append(.navigationFinished) }
        return out
    }

    /// Tool schema for a condition object.
    static var schema: JSONSchema {
        .object(properties: [
            .init("selector_exists", .string(description: "CSS selector that must exist"), required: false),
            .init("selector_gone", .string(description: "CSS selector that must not exist"), required: false),
            .init("url_matches", .string(description: "Regex the URL must match"), required: false),
            .init("text_appears", .string(description: "Text that must appear on the page"), required: false),
            .init("js_true", .string(description: "JS expression that must be truthy"), required: false),
            .init("navigation_finished", .boolean(description: "Wait for a navigation to finish"), required: false),
        ], description: "At least one condition; the first that holds completes the wait.")
    }
}

nonisolated enum WaitOutcome: Sendable, Equatable {
    case matched(WaitCondition)
    case timedOut
}
