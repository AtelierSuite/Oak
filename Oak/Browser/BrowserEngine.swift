import Foundation
import Observation

/// Owns the `WKWebView` and exposes page observation and JavaScript (#4).
@MainActor
@Observable
final class BrowserEngine {
    var url: URL?
    var title: String = ""
    var isLoading = false
    var estimatedProgress: Double = 0
    var canGoBack = false
    var canGoForward = false

    init() {}
}
