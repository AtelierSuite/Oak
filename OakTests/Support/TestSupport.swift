import Foundation
import WebKit
@testable import Oak
#if os(iOS)
import UIKit
#else
import AppKit
#endif

final class FixtureBundleToken {}

enum Fixtures {
    static func html(_ name: String) throws -> String {
        let bundle = Bundle(for: FixtureBundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: "html") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name])
        }
        var html = try String(contentsOf: url, encoding: .utf8)
        // Inline vendored scripts (fixtures are loaded from a string, not from files).
        for script in ["react.production.min.js", "react-dom.production.min.js"] {
            let tag = "<script src=\"vendor/\(script)\"></script>"
            guard html.contains(tag),
                  let jsURL = bundle.url(forResource: (script as NSString).deletingPathExtension, withExtension: "js") else { continue }
            html = html.replacingOccurrences(of: tag, with: "<script>" + (try String(contentsOf: jsURL, encoding: .utf8)) + "</script>")
        }
        return html
    }

    static func text(_ name: String, ext: String) throws -> String {
        let bundle = Bundle(for: FixtureBundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: ext) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).\(ext)"])
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static let baseURL = URL(string: "https://fixture.test/")!
}

@MainActor
enum TestBrowser {
    #if os(iOS)
    private static var windows: [UIWindow] = []
    #else
    private static var windows: [NSWindow] = []
    #endif

    /// A BrowserEngine with a non-persistent store, hosted in an on-screen window.
    static func make(width: CGFloat = 390, height: CGFloat = 700) -> BrowserEngine {
        let engine = BrowserEngine(dataStore: .nonPersistent())
        host(engine, width: width, height: height)
        return engine
    }

    /// Puts an engine's web view in an on-screen window.
    static func host(_ engine: BrowserEngine, width: CGFloat = 390, height: CGFloat = 700) {
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        #if os(iOS)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
        window.frame = frame
        let vc = UIViewController()
        vc.view.frame = frame
        engine.webView.frame = frame
        vc.view.addSubview(engine.webView)
        // Keep the active tab (#51) on screen.
        engine.onActiveTabChange = { [weak view = vc.view] active in
            guard let view else { return }
            view.subviews.forEach { $0.removeFromSuperview() }
            active.frame = view.bounds
            view.addSubview(active)
        }
        window.rootViewController = vc
        window.isHidden = false
        windows.append(window)
        #else
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        engine.webView.frame = frame
        window.contentView = engine.webView
        engine.onActiveTabChange = { [weak window] active in
            active.frame = frame
            window?.contentView = active
        }
        window.orderFront(nil)
        windows.append(window)
        #endif
    }

    static func load(_ fixture: String, width: CGFloat = 390, height: CGFloat = 700) async throws -> BrowserEngine {
        let engine = make(width: width, height: height)
        try await engine.loadHTML(try Fixtures.html(fixture), baseURL: Fixtures.baseURL)
        return engine
    }
}
