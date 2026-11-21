import SwiftUI
import WebKit

/// Hosts the active tab's `WKWebView` (we need snapshot, hit-test and event control, so we don't
/// use SwiftUI's `WebView`). `active` is passed in so switching tabs (#51) updates the view.
#if os(iOS)
struct WebViewContainer: UIViewRepresentable {
    let active: OakWebView

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        install(active, in: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if host.subviews.first !== active { install(active, in: host) }
    }

    private func install(_ webView: OakWebView, in host: UIView) {
        host.subviews.forEach { $0.removeFromSuperview() }
        // The status line floats over the page in a top safe-area bar: blur under it softly.
        webView.scrollView.topEdgeEffect.style = .soft
        // The web view ignores the safe area; `BrowserEngine.setObscuredInsets` insets it for
        // the bars instead, so UIKit mustn't add the (zero) safe area on top.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.frame = host.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(webView)
    }
}
#else
struct WebViewContainer: NSViewRepresentable {
    let active: OakWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        install(active, in: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        if host.subviews.first !== active { install(active, in: host) }
    }

    private func install(_ webView: OakWebView, in host: NSView) {
        host.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }
}
#endif
