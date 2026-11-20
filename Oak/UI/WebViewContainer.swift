import SwiftUI
import WebKit

/// Hosts the engine's `WKWebView` (we need snapshot, hit-test and event control, so we don't
/// use SwiftUI's `WebView`).
#if os(iOS)
struct WebViewContainer: UIViewRepresentable {
    let engine: BrowserEngine

    func makeUIView(context: Context) -> OakWebView {
        // The status line floats over the page in a top safe-area bar: blur under it softly.
        engine.webView.scrollView.topEdgeEffect.style = .soft
        // The web view ignores the safe area; `BrowserEngine.setObscuredInsets` insets it for
        // the bars instead, so UIKit mustn't add the (zero) safe area on top.
        engine.webView.scrollView.contentInsetAdjustmentBehavior = .never
        return engine.webView
    }
    func updateUIView(_ uiView: OakWebView, context: Context) {}
}
#else
struct WebViewContainer: NSViewRepresentable {
    let engine: BrowserEngine

    func makeNSView(context: Context) -> OakWebView { engine.webView }
    func updateNSView(_ nsView: OakWebView, context: Context) {}
}
#endif
