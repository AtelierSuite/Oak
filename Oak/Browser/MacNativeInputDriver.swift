#if os(macOS)
import AppKit
import Carbon.HIToolbox
import WebKit

/// macOS input via `NSEvent`s sent straight to the web view's responder methods (#5).
///
/// WebKit treats these as user input, so the page sees `isTrusted == true` events (verified
/// by the spike; see `NativeInputSpike`). Because we call the responder methods directly they
/// bypass the user-input lock from #6, which works through hit-testing.
/// Element resolution, scrolling into view, cover checks, settling and diffs are shared with
/// the JS driver. Scroll, select and hover use the JS path (synthesized mouse moves don't reach
/// WebKit, so hover events would be lost).
///
/// Spike result (macOS 27.2 VM): mousedown/mouseup/click/pointer events, keydown/keyup and
/// beforeinput/input all arrive with `isTrusted == true`; a button gated on a trusted click works.
@MainActor
final class MacNativeInputDriver: JSInputDriver {
    private var eventNumber = 1000

    private var webView: OakWebView { engine.webView }

    override func click(_ target: Target, button: MouseButton = .left, clickCount: Int = 1) async throws -> ActionReport {
        // Points inside a cross-origin frame (#52) are frame-local; use the JS path there.
        if target.frameID != nil { return try await super.click(target, button: button, clickCount: clickCount) }
        let p = try await prepare(target)
        let point = try windowPoint(css: p)
        return try await perform("Clicked \(target.summary)") {
            try await self.synthesizeClick(at: point, button: button, clickCount: clickCount)
            return ["ok": true]
        }
    }

    // Hover stays on the JS path: the spike showed WebKit ignores synthesized `mouseMoved`
    // events (sent to the view or through the window), so native hover has no effect.

    override func press(_ keys: KeyCombo) async throws -> ActionReport {
        guard let key = Self.keyInfo(for: keys.key) else { return try await super.press(keys) }
        return try await perform("Pressed \(Self.describe(keys))") {
            try self.sendKey(characters: key.characters, keyCode: key.keyCode, modifiers: Self.flags(keys))
            return ["ok": true]
        }
    }

    override func type(_ text: String, into target: Target?, clearFirst: Bool, submit: Bool = false) async throws -> ActionReport {
        if target?.frameID != nil { return try await super.type(text, into: target, clearFirst: clearFirst, submit: submit) }
        // Focus, optionally clear, type, and optionally submit in a single perform() cycle.
        let focusPoint: NSPoint? = if let target { try windowPoint(css: try await prepare(target)) } else { nil }
        let report = try await perform("Typed \(text.count) characters", mayNavigate: submit) {
            if let focusPoint {
                try await self.synthesizeClick(at: focusPoint, button: .left, clickCount: 1)
            }
            if clearFirst {
                try self.sendKey(characters: "a", keyCode: UInt16(kVK_ANSI_A), modifiers: .command)
                try self.sendKey(characters: "\u{7f}", keyCode: UInt16(kVK_Delete), modifiers: [])
            }
            for ch in text {
                let s = String(ch)
                if s == "\n" {
                    // Shift+Return, because plain Return sends the message in many chat boxes.
                    try self.sendKey(characters: "\r", keyCode: UInt16(kVK_Return), modifiers: .shift)
                } else {
                    try self.sendKey(characters: s, keyCode: 0, modifiers: [], typing: true)
                }
            }
            if submit {
                try self.sendKey(characters: "\r", keyCode: UInt16(kVK_Return), modifiers: [])
                return ["ok": true, "effect": "pressed Enter"]
            }
            return ["ok": true]
        }
        guard !submit else { return report }
        // The click above focused the target; read back whatever is focused now.
        return await checkTyped(text, ref: nil, clearFirst: clearFirst, report: report)
    }

    // MARK: Events

    private func synthesize(_ body: () throws -> Void) rethrows {
        webView.isSynthesizing = true
        defer { webView.isSynthesizing = false }
        try body()
    }

    private func synthesizeClick(at point: NSPoint, button: MouseButton, clickCount: Int) async throws {
        let (down, up): (NSEvent.EventType, NSEvent.EventType) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle: (.otherMouseDown, .otherMouseUp)
        }
        for i in 1...max(1, clickCount) {
            let d = try mouseEvent(down, at: point, clickCount: i)
            let u = try mouseEvent(up, at: point, clickCount: i)
            synthesize {
                switch button {
                case .left: webView.mouseDown(with: d); webView.mouseUp(with: u)
                case .right: webView.rightMouseDown(with: d); webView.rightMouseUp(with: u)
                case .middle: webView.otherMouseDown(with: d); webView.otherMouseUp(with: u)
                }
            }
            // WebKit processes events asynchronously in the web process.
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1) throws -> NSEvent {
        guard let window = webView.window else { throw InputError.failed("The web view has no window") }
        eventNumber += 1
        guard let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         eventNumber: eventNumber, clickCount: clickCount,
                                         pressure: type == .mouseMoved ? 0 : 1) else {
            throw InputError.failed("Could not create a mouse event")
        }
        return e
    }

    private func sendKey(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags, typing: Bool = false) throws {
        guard let window = webView.window else { throw InputError.failed("The web view has no window") }
        // Key events go to the first responder inside WebKit; make the web view first responder
        // for the synthesized events only (the lock drops real keystrokes, #6).
        if window.firstResponder !== webView { window.makeFirstResponder(webView) }
        let ignoring = modifiers.contains(.shift) ? characters : characters.lowercased()
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: characters,
                             charactersIgnoringModifiers: typing ? characters : ignoring,
                             isARepeat: false, keyCode: keyCode)
        }
        guard let down = event(.keyDown), let up = event(.keyUp) else {
            throw InputError.failed("Could not create a key event")
        }
        synthesize {
            if modifiers.contains(.command) {
                if !webView.performKeyEquivalent(with: down) { webView.keyDown(with: down) }
            } else {
                webView.keyDown(with: down)
            }
            webView.keyUp(with: up)
        }
    }

    // MARK: Coordinates

    /// Converts a CSS px point (from `prepare`) to window coordinates.
    private func windowPoint(css p: JSONValue) throws -> NSPoint {
        guard let x = p["x"]?.doubleValue, let y = p["y"]?.doubleValue else {
            throw InputError.failed("No point to act on")
        }
        let scale = webView.pageZoom * webView.magnification
        let inset = webView.obscuredContentInsets
        let vx = x * scale + inset.left
        let vy = y * scale + inset.top
        let local = NSPoint(x: vx, y: webView.isFlipped ? vy : webView.bounds.height - vy)
        return webView.convert(local, to: nil)
    }

    // MARK: Keys

    struct KeyInfo { let characters: String; let keyCode: UInt16 }

    static func keyInfo(for key: String) -> KeyInfo? {
        func fn(_ c: Int) -> String { String(Character(UnicodeScalar(UInt32(c))!)) }
        switch key {
        case "Enter": return KeyInfo(characters: "\r", keyCode: UInt16(kVK_Return))
        case "Tab": return KeyInfo(characters: "\t", keyCode: UInt16(kVK_Tab))
        case "Escape": return KeyInfo(characters: "\u{1b}", keyCode: UInt16(kVK_Escape))
        case "Backspace": return KeyInfo(characters: "\u{7f}", keyCode: UInt16(kVK_Delete))
        case "Delete": return KeyInfo(characters: fn(NSDeleteFunctionKey), keyCode: UInt16(kVK_ForwardDelete))
        case "Space": return KeyInfo(characters: " ", keyCode: UInt16(kVK_Space))
        case "ArrowUp": return KeyInfo(characters: fn(NSUpArrowFunctionKey), keyCode: UInt16(kVK_UpArrow))
        case "ArrowDown": return KeyInfo(characters: fn(NSDownArrowFunctionKey), keyCode: UInt16(kVK_DownArrow))
        case "ArrowLeft": return KeyInfo(characters: fn(NSLeftArrowFunctionKey), keyCode: UInt16(kVK_LeftArrow))
        case "ArrowRight": return KeyInfo(characters: fn(NSRightArrowFunctionKey), keyCode: UInt16(kVK_RightArrow))
        case "Home": return KeyInfo(characters: fn(NSHomeFunctionKey), keyCode: UInt16(kVK_Home))
        case "End": return KeyInfo(characters: fn(NSEndFunctionKey), keyCode: UInt16(kVK_End))
        case "PageUp": return KeyInfo(characters: fn(NSPageUpFunctionKey), keyCode: UInt16(kVK_PageUp))
        case "PageDown": return KeyInfo(characters: fn(NSPageDownFunctionKey), keyCode: UInt16(kVK_PageDown))
        default:
            guard key.count == 1 else { return nil }
            let code = letterKeyCodes[key.lowercased()] ?? 0
            return KeyInfo(characters: key, keyCode: code)
        }
    }

    private static let letterKeyCodes: [String: UInt16] = [
        "a": UInt16(kVK_ANSI_A), "c": UInt16(kVK_ANSI_C), "v": UInt16(kVK_ANSI_V), "x": UInt16(kVK_ANSI_X),
        "z": UInt16(kVK_ANSI_Z), "f": UInt16(kVK_ANSI_F), "l": UInt16(kVK_ANSI_L), "r": UInt16(kVK_ANSI_R),
    ]

    static func flags(_ k: KeyCombo) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if k.ctrl { f.insert(.control) }
        if k.alt { f.insert(.option) }
        if k.shift { f.insert(.shift) }
        if k.meta { f.insert(.command) }
        return f
    }
}
#endif
