import Foundation
import Observation
import WebKit

/// A JS dialog (`alert`/`confirm`/`prompt`) waiting for an answer.
nonisolated struct PendingDialog: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case alert, confirm, prompt }

    let id: UUID
    let kind: Kind
    let message: String
    let defaultText: String?
    let host: String

    init(kind: Kind, message: String, defaultText: String?, host: String) {
        self.id = UUID()
        self.kind = kind
        self.message = message
        self.defaultText = defaultText
        self.host = host
    }

    var summary: String {
        var s = "\(kind.rawValue) \(JSONValue.string(JSBridge.truncate(message, limit: 300)).jsonString)"
        if kind == .prompt, let d = defaultText { s += " default=\(JSONValue.string(d).jsonString)" }
        return s
    }

    static func == (a: PendingDialog, b: PendingDialog) -> Bool { a.id == b.id }
}

enum BrowserError: Error, LocalizedError {
    case invalidURL(String)
    case navigationTimeout(URL)
    case navigationFailed(String)
    case navigationBlocked(String)
    case noDialog
    case snapshotFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let s): "Invalid URL: \(s)"
        case .navigationTimeout(let u): "Timed out loading \(u.absoluteString) (the page may still be loading)"
        case .navigationFailed(let m): "Navigation failed: \(m)"
        case .navigationBlocked(let m): "Navigation blocked: \(m)"
        case .noDialog: "There is no pending dialog"
        case .snapshotFailed(let m): "Screenshot failed: \(m)"
        }
    }
}

/// Owns the `WKWebView` and exposes navigation, page observation and JavaScript (#4).
@MainActor
@Observable
final class BrowserEngine: NSObject {
    // Published page state (KVO → Observation).
    private(set) var url: URL?
    private(set) var title: String = ""
    private(set) var isLoading = false
    private(set) var estimatedProgress: Double = 0
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    /// A JS dialog waiting for an answer. When `agentHandlesDialogs` is true the agent answers
    /// it with the `dialog` tool; otherwise the UI shows it natively.
    private(set) var pendingDialog: PendingDialog?
    var agentHandlesDialogs = false

    /// Hosts visited during the current task (recorded for the transcript, #15).
    private(set) var visitedHosts: [String] = []

    /// Returns a reason string to block a navigation to `URL`, or nil to allow it (#15 domain scope).
    @ObservationIgnored var navigationGate: ((URL) -> String?)?

    @ObservationIgnored let webView: OakWebView
    @ObservationIgnored let bridge: JSBridge
    @ObservationIgnored let events = NavigationEventHub()
    @ObservationIgnored private(set) lazy var observer = PageObserver(engine: self)
    /// Clicks and keys. macOS uses native `NSEvent`s (trusted); iOS uses JS events (#5).
    @ObservationIgnored private(set) lazy var input: any InputDriver = Self.makeInputDriver(self)

    static func makeInputDriver(_ engine: BrowserEngine, native: Bool = true) -> any InputDriver {
        #if os(macOS)
        if native { return MacNativeInputDriver(engine: engine) }
        #endif
        return JSInputDriver(engine: engine)
    }

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var dialogCompletion: ((Bool, String?) -> Void)?

    static let welcomeURL = URL(string: "about:blank")!

    init(dataStore: WKWebsiteDataStore = .default(), schemeHandlers: [String: any WKURLSchemeHandler] = [:]) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        for (scheme, handler) in schemeHandlers { configuration.setURLSchemeHandler(handler, forURLScheme: scheme) }
        configuration.applicationNameForUserAgent = "Oak/1.0"
        configuration.userContentController.addUserScript(JSBridge.helpersScript)
        configuration.userContentController.addUserScript(JSBridge.activityScript)
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let webView = OakWebView(frame: .zero, configuration: configuration)
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView
        self.bridge = JSBridge(webView: webView)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observeWebView()
    }

    isolated deinit {
        // WebKit raises if a dialog completion handler is released without being called.
        dialogCompletion?(false, nil)
    }

    private func observeWebView() {
        func observe<V>(_ kp: KeyPath<OakWebView, V>) {
            observations.append(webView.observe(kp, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.syncState() }
            })
        }
        observe(\.url)
        observe(\.title)
        observe(\.isLoading)
        observe(\.estimatedProgress)
        observe(\.canGoBack)
        observe(\.canGoForward)
        syncState()
    }

    /// Tells WebKit which edges of the view the system and Oak's bars cover, so pages lay out
    /// and scroll their content clear of them while still drawing edge to edge underneath.
    /// The web view ignores the safe area (so it can sit under the glass bars), which leaves its
    /// own safe-area insets at zero; these come from SwiftUI's safe area instead.
    func setObscuredInsets(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        #if os(iOS)
        let insets = UIEdgeInsets(top: top, left: left, bottom: bottom, right: right)
        let scrollView = webView.scrollView
        let current = scrollView.contentInset
        func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 0.5 }
        guard !(same(current.top, top) && same(current.left, left)
                && same(current.bottom, bottom) && same(current.right, right)) else { return }
        // A page scrolled to the top stays at the top when a bar appears or grows, rather than
        // sliding under it.
        let wasAtTop = scrollView.contentOffset.y <= -current.top + 1
        // The scroll view's inset sets how far content scrolls (so the end of the page clears
        // the bottom bar); the obscured insets tell WebKit what's visible, for fixed-position
        // elements and scrolling things into view.
        scrollView.contentInset = insets
        scrollView.scrollIndicatorInsets = insets
        webView.obscuredContentInsets = insets
        if wasAtTop, !scrollView.isTracking {
            scrollView.contentOffset.y = -top
        }
        #else
        let current = webView.obscuredContentInsets
        guard current.top != top || current.left != left || current.bottom != bottom || current.right != right
        else { return }
        webView.obscuredContentInsets = NSEdgeInsets(top: top, left: left, bottom: bottom, right: right)
        #endif
    }

    /// Loads the bundled welcome page as `about:blank`.
    func loadWelcomePage() {
        guard let url = Bundle.main.url(forResource: "welcome", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else { return }
        webView.loadHTMLString(html, baseURL: Self.welcomeURL)
    }

    private func syncState() {
        if url != webView.url { url = webView.url }
        let t = webView.title ?? ""
        if title != t { title = t }
        if isLoading != webView.isLoading { isLoading = webView.isLoading }
        if estimatedProgress != webView.estimatedProgress { estimatedProgress = webView.estimatedProgress }
        if canGoBack != webView.canGoBack { canGoBack = webView.canGoBack }
        if canGoForward != webView.canGoForward { canGoForward = webView.canGoForward }
    }

    // MARK: Navigation

    /// Adds `https://` when the input has no scheme.
    static func normalizedURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") {
            return URL(string: trimmed)
                ?? trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
        }
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https", "about", "data", "oak-test", "file"].contains(scheme) {
            return url
        }
        if trimmed.contains("://") { return URL(string: trimmed) }
        return URL(string: "https://" + trimmed)
    }

    /// Loads `input` and waits for the navigation to finish (or `timeout`).
    @discardableResult
    func navigate(to input: String, timeout: Double = 15) async throws -> URL {
        guard let url = Self.normalizedURL(input) else { throw BrowserError.invalidURL(input) }
        if let reason = navigationGate?(url) {
            events.publish(.blocked(url, reason))
            throw BrowserError.navigationBlocked(reason)
        }
        let stream = events.stream()
        webView.load(URLRequest(url: url))
        try await waitForLoad(stream: stream, timeout: timeout, target: url)
        return webView.url ?? url
    }

    func loadHTML(_ html: String, baseURL: URL? = nil, timeout: Double = 15) async throws {
        let stream = events.stream()
        webView.loadHTMLString(html, baseURL: baseURL)
        try await waitForLoad(stream: stream, timeout: timeout, target: baseURL ?? Self.welcomeURL)
    }

    func goBack() async { await performHistoryNavigation { $0.goBack() } }
    func goForward() async { await performHistoryNavigation { $0.goForward() } }
    func reload() async { await performHistoryNavigation { $0.reload() } }

    private func performHistoryNavigation(_ action: (WKWebView) -> WKNavigation?) async {
        let stream = events.stream()
        guard action(webView) != nil else { return }
        try? await waitForLoad(stream: stream, timeout: 15, target: webView.url ?? Self.welcomeURL)
    }

    private func waitForLoad(stream: AsyncStream<NavigationEvent>, timeout: Double, target: URL) async throws {
        let outcome: NavigationEvent? = await withTaskGroup(of: NavigationEvent?.self) { group in
            group.addTask {
                for await event in stream {
                    switch event {
                    case .finished, .failed, .blocked, .downloadBlocked: return event
                    default: continue
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        switch outcome {
        case .failed(_, let message): throw BrowserError.navigationFailed(message)
        case .blocked(_, let reason): throw BrowserError.navigationBlocked(reason)
        case .downloadBlocked: throw BrowserError.navigationFailed("download blocked")
        case .finished: return
        default: throw BrowserError.navigationTimeout(target)
        }
    }

    // MARK: Waiting

    /// Waits until any condition holds. Checks run on navigation events and every 500 ms,
    /// and keep running across navigations.
    func waitFor(_ conditions: [WaitCondition], timeout: Double) async -> WaitOutcome {
        let deadline = ContinuousClock.now + .seconds(timeout)
        let stream = events.stream()
        var iterator = stream.makeAsyncIterator()
        var navigationFinished = false
        let jsConditions = conditions.compactMap { c in c.jsKind.map { (c, $0) } }
        let jsArgs: JSONValue = .array(jsConditions.map { ["kind": .string($0.1), "value": .string($0.0.value)] })

        while !Task.isCancelled {
            if navigationFinished, conditions.contains(.navigationFinished) {
                return .matched(.navigationFinished)
            }
            if !jsConditions.isEmpty,
               let index = try? await bridge.callHelper("checkAny", [jsArgs], timeout: 5).intValue,
               index >= 0, index < jsConditions.count {
                return .matched(jsConditions[index].0)
            }
            let remaining = deadline - ContinuousClock.now
            if remaining <= .zero { return .timedOut }
            // Wake on the next navigation event or after 500 ms.
            let wait = min(remaining, .milliseconds(500))
            let event = await Self.next(&iterator, within: wait)
            if case .finished = event { navigationFinished = true }
        }
        return .timedOut
    }

    private static func next(_ iterator: inout AsyncStream<NavigationEvent>.Iterator,
                             within duration: Duration) async -> NavigationEvent? {
        // Polling a single iterator with a timeout: race a sleep against `next()` by moving the
        // iterator into a task and back.
        let box = IteratorBox(iterator)
        let result: NavigationEvent? = await withTaskGroup(of: NavigationEvent?.self) { group in
            group.addTask { await box.next() }
            group.addTask { try? await Task.sleep(for: duration); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        iterator = box.iterator
        return result
    }

    // MARK: Dialogs

    /// Answers the pending dialog. `accept` confirms (OK); `text` fills a prompt.
    func resolveDialog(accept: Bool, text: String?) throws {
        guard let completion = dialogCompletion else { throw BrowserError.noDialog }
        dialogCompletion = nil
        pendingDialog = nil
        completion(accept, text)
    }

    private func present(_ dialog: PendingDialog, completion: @escaping (Bool, String?) -> Void) {
        // A newer dialog replaces an unanswered one (the old one is dismissed).
        if let previous = dialogCompletion { previous(false, nil) }
        pendingDialog = dialog
        dialogCompletion = completion
        bridge.abortInFlight(.dialogOpened)
    }

    // MARK: Task lifecycle

    /// Starts a task's record of visited hosts with the current page's host.
    func resetVisitedHosts() {
        visitedHosts = []
        recordVisit(webView.url)
    }

    fileprivate func recordVisit(_ url: URL?) {
        guard let host = url?.host(), visitedHosts.last != host else { return }
        visitedHosts.append(host)
    }
}

/// Lets an `AsyncStream` iterator be used from a child task and handed back.
private final class IteratorBox: @unchecked Sendable {
    var iterator: AsyncStream<NavigationEvent>.Iterator
    init(_ iterator: AsyncStream<NavigationEvent>.Iterator) { self.iterator = iterator }
    func next() async -> NavigationEvent? { await iterator.next() }
}

// MARK: - WKNavigationDelegate

extension BrowserEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .allow }
        if navigationAction.targetFrame?.isMainFrame ?? true, let reason = navigationGate?(url) {
            events.publish(.blocked(url, reason))
            return .cancel
        }
        // target=_blank: load in the same web view.
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
            return .cancel
        }
        if navigationAction.shouldPerformDownload { events.publish(.downloadBlocked(url)); return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy {
        if !navigationResponse.canShowMIMEType {
            events.publish(.downloadBlocked(navigationResponse.response.url))
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        events.publish(.started(webView.url))
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        recordVisit(webView.url)
        events.publish(.committed(webView.url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        events.publish(.finished(webView.url))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        publishFailure(error, url: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: any Error) {
        publishFailure(error, url: webView.url)
    }

    private func publishFailure(_ error: any Error, url: URL?) {
        let ns = error as NSError
        // Cancelled navigations (superseded by another load, or a download we cancelled) are not failures.
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return } // frame load interrupted
        events.publish(.failed(url, ns.localizedDescription))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        events.publish(.failed(webView.url, "web content process terminated"))
        webView.reload()
    }
}

// MARK: - WKUIDelegate

extension BrowserEngine: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // window.open → same web view.
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        present(PendingDialog(kind: .alert, message: message, defaultText: nil, host: frame.securityOrigin.host)) { _, _ in
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        present(PendingDialog(kind: .confirm, message: message, defaultText: nil, host: frame.securityOrigin.host)) { ok, _ in
            completionHandler(ok)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (String?) -> Void) {
        present(PendingDialog(kind: .prompt, message: prompt, defaultText: defaultText, host: frame.securityOrigin.host)) { ok, text in
            completionHandler(ok ? (text ?? defaultText ?? "") : nil)
        }
    }
}
