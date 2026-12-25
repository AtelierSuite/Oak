import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A compact, model-friendly view of the page.
struct PageSnapshot: Sendable {
    enum Mode: String, Sendable, CaseIterable {
        /// Viewport only, ~1.5k tokens. The default for Private Cloud Compute.
        case compact
        /// The whole page, ~8k tokens.
        case full
    }

    struct Element: Sendable, Equatable {
        let ref: String
        let role: String
        let name: String
        let value: String?
        let rect: CGRect
        let inViewport: Bool
    }

    let text: String
    let elements: [Element]
    let url: String
    let title: String
}

/// A viewport screenshot, scaled so its long edge is at most `maxDimension` px.
struct PageScreenshot: Sendable {
    let png: Data
    let pixelSize: CGSize
    /// CSS px per screenshot px. Multiply model coordinates by this to get CSS px.
    let cssPerPixel: Double

    func cssPoint(fromScreenshot p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * cssPerPixel, y: p.y * cssPerPixel)
    }
}

/// Observation helpers for the agent: snapshot, screenshot and text (#4).
@MainActor
final class PageObserver {
    static let defaultMaxScreenshotDimension = 1568

    private unowned let engine: BrowserEngine
    /// The most recent screenshot's scale, used to convert model coordinates (#5).
    private(set) var lastScreenshot: PageScreenshot?

    init(engine: BrowserEngine) {
        self.engine = engine
    }

    // MARK: Snapshot

    func find(filters: [String: JSONValue], limit: Int) async throws -> String {
        if engine.pendingDialog != nil { throw JSBridgeError.dialogOpened }
        let result = try await engine.bridge.callHelper("find", [.object(filters), .number(Double(limit))])
        var lines = result["lines"]?.arrayValue?.compactMap(\.stringValue) ?? []
        var seen: Set<String> = []
        for frame in engine.isolatedFrames {
            guard lines.count < limit else { break }
            try Task.checkCancellation()
            let args: [JSONValue] = [.object(filters), .number(Double(limit - lines.count))]
            guard let frameResult = try? await engine.bridge.callHelper("find", args, frame: frame.id, timeout: 5),
                  let key = frameResult["frameKey"]?.stringValue, key == frame.key, seen.insert(key).inserted else { continue }
            for line in frameResult["lines"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                lines.append("[f\(frame.id):" + line.dropFirst())
            }
        }
        return lines.isEmpty ? "No matching controls or headings." : lines.joined(separator: "\n")
    }

    func snapshot(mode: PageSnapshot.Mode = .compact, maxChars: Int? = nil, textOnly: Bool = false) async throws -> PageSnapshot {
        if let dialog = engine.pendingDialog {
            // A modal JS dialog blocks the page's scripts; report it without touching the page.
            let text = """
                Page: \(JSONValue.string(engine.title).jsonString) \(engine.url?.absoluteString ?? "")
                Pending dialog: \(dialog.summary)
                (The page is blocked until the dialog is answered with the dialog tool.)
                """
            return PageSnapshot(text: text, elements: [], url: engine.url?.absoluteString ?? "", title: engine.title)
        }
        var options: [String: JSONValue] = ["mode": .string(mode.rawValue), "textOnly": .bool(textOnly)]
        if let maxChars { options["maxChars"] = .number(Double(maxChars)) }
        let result = try await engine.bridge.callHelper("snapshot", [.object(options)])
        var text = result["text"]?.stringValue ?? ""
        var elements = Self.elements(result, prefix: "")
        // Cross-origin frames the page can't reach into (#52), each with frame-prefixed refs.
        var seen: Set<String> = []
        var frameOptions = options
        frameOptions["bare"] = true
        frameOptions["maxChars"] = .number(Double(maxChars ?? (mode == .compact ? 3000 : 12000)))
        for frame in engine.isolatedFrames {
            guard let r = try? await engine.bridge.callHelper("snapshot", [.object(frameOptions)], frame: frame.id, timeout: 5),
                  let key = r["frameKey"]?.stringValue, key == frame.key, seen.insert(key).inserted else {
                engine.dropFrame(frame.id)
                continue
            }
            let prefix = "f\(frame.id):"
            let body = (r["text"]?.stringValue ?? "").replacingOccurrences(of: "[e", with: "[" + prefix + "e")
            text += "\nFrame f\(frame.id) (cross-origin iframe, \(r["url"]?.stringValue ?? "")); its refs start with \(prefix):\n" + body
            elements += Self.elements(r, prefix: prefix)
        }
        return PageSnapshot(text: text, elements: elements,
                            url: result["url"]?.stringValue ?? "", title: result["title"]?.stringValue ?? "")
    }

    private static func elements(_ result: JSONValue, prefix: String) -> [PageSnapshot.Element] {
        (result["elements"]?.arrayValue ?? []).compactMap { e in
            guard let ref = e["ref"]?.stringValue, let role = e["role"]?.stringValue else { return nil }
            let r = e["rect"]
            return PageSnapshot.Element(
                ref: prefix + ref, role: role, name: e["name"]?.stringValue ?? "",
                value: e["value"]?.stringValue,
                rect: CGRect(x: r?["x"]?.doubleValue ?? 0, y: r?["y"]?.doubleValue ?? 0,
                             width: r?["width"]?.doubleValue ?? 0, height: r?["height"]?.doubleValue ?? 0),
                inViewport: e["inViewport"]?.boolValue ?? false)
        }
    }

    // MARK: Text

    func readText(ref: String? = nil, maxChars: Int = 4000) async throws -> (text: String, truncated: Bool) {
        let result = try await engine.bridge.callHelper("readText", [ref.map(JSONValue.string) ?? .null, .number(Double(maxChars))])
        var text = result["text"]?.stringValue ?? ""
        var truncated = result["truncated"]?.boolValue ?? false
        // The whole page includes the text of cross-origin frames (#52).
        if ref == nil {
            for frame in engine.isolatedFrames where text.count < maxChars {
                guard let r = try? await engine.bridge.callHelper("readText", [.null, .number(Double(maxChars - text.count))],
                                                                  frame: frame.id, timeout: 5),
                      let t = r["text"]?.stringValue, !t.isEmpty else { continue }
                text += "\n[Frame f\(frame.id)]\n" + t
                if r["truncated"]?.boolValue == true { truncated = true }
            }
        }
        return (text, truncated)
    }

    func selectedText(maxChars: Int = 2000) async -> String? {
        guard engine.pendingDialog == nil else { return nil }
        if let result = try? await engine.bridge.callHelper("selectedText", [.number(Double(maxChars))], timeout: 3),
           let text = result["text"]?.stringValue, !text.isEmpty {
            return result["truncated"]?.boolValue == true ? text + "…" : text
        }
        for frame in engine.isolatedFrames {
            if let result = try? await engine.bridge.callHelper("selectedText", [.number(Double(maxChars))], frame: frame.id, timeout: 3),
               let text = result["text"]?.stringValue, !text.isEmpty {
                return result["truncated"]?.boolValue == true ? text + "…" : text
            }
        }
        return nil
    }

    // MARK: Hit testing

    /// The element at a point in viewport CSS px.
    func element(atCSSPoint p: CGPoint) async throws -> (ref: String, tag: String, name: String)? {
        let r = try await engine.bridge.callHelper("elementAtPoint", [.number(p.x), .number(p.y)])
        guard let ref = r["ref"]?.stringValue else { return nil }
        return (ref, r["tag"]?.stringValue ?? "", r["name"]?.stringValue ?? "")
    }

    // MARK: Screenshot

    func screenshot(maxDimension: Int = PageObserver.defaultMaxScreenshotDimension) async throws -> PageScreenshot {
        let webView = engine.webView
        let config = WKSnapshotConfiguration()
        config.rect = Self.viewportRect(of: webView)
        config.afterScreenUpdates = true
        let image = try await webView.takeSnapshot(configuration: config)
        guard let cg = Self.cgImage(image) else { throw BrowserError.snapshotFailed("no image") }

        let viewportWidth = (try? await engine.bridge.evaluate("return window.innerWidth;").doubleValue)
            .flatMap { $0 } ?? Double(webView.bounds.width)
        let srcW = Double(cg.width), srcH = Double(cg.height)
        let scale = min(1, Double(maxDimension) / max(srcW, srcH))
        let outW = max(1, Int((srcW * scale).rounded())), outH = max(1, Int((srcH * scale).rounded()))
        guard let png = Self.pngData(cg, width: outW, height: outH) else {
            throw BrowserError.snapshotFailed("PNG encoding failed")
        }
        let shot = PageScreenshot(png: png, pixelSize: CGSize(width: outW, height: outH),
                                  cssPerPixel: viewportWidth / Double(outW))
        lastScreenshot = shot
        return shot
    }

    /// The part of the web view that shows the CSS viewport (excludes safe-area insets that the
    /// page is laid out below, such as the status bar).
    static func viewportRect(of webView: WKWebView) -> CGRect {
        #if os(iOS)
        let i = webView.scrollView.adjustedContentInset
        return CGRect(x: i.left, y: i.top, width: webView.bounds.width - i.left - i.right,
                      height: webView.bounds.height - i.top - i.bottom)
        #else
        return webView.bounds
        #endif
    }

    #if os(iOS)
    private static func cgImage(_ image: UIImage) -> CGImage? { image.cgImage }
    #else
    private static func cgImage(_ image: NSImage) -> CGImage? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    #endif

    nonisolated static func pngData(_ image: CGImage, width: Int, height: Int) -> Data? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
