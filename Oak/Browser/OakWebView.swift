import WebKit

/// Our `WKWebView` subclass. `ControlArbiter` (#6) locks user input through it.
final class OakWebView: WKWebView {
    /// The tab this web view belongs to in the tab UI, once it has one.
    var tabKey: UUID?
    var documentID = UUID()
    var secretFrames: Set<Int> = []
    var onAskAboutSelection: (() -> Void)?

    /// When true, user input is blocked (the agent has control). Programmatic JS and the
    /// macOS native input path in `InputDriver` still work.
    var isUserInputLocked = false {
        didSet { userInputLockChanged() }
    }

    /// When the user last touched, clicked or typed in this web view; popups the page opens
    /// within a second of it are allowed (#51).
    private var lastUserInput: ContinuousClock.Instant?

    var hadRecentUserInput: Bool {
        lastUserInput.map { ContinuousClock.now - $0 < .seconds(1) } ?? false
    }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
        isUserInputLocked ? nil : super.hitTest(point)
    }

    // Real user events are dropped while locked; synthesized ones (#5) pass.
    private var dropsUserInput: Bool { isUserInputLocked && !isSynthesizing }

    override func keyDown(with event: NSEvent) {
        if dropsUserInput { return }
        if !isSynthesizing { lastUserInput = .now }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if dropsUserInput { return }
        super.keyUp(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if dropsUserInput { return }
        if !isSynthesizing { lastUserInput = .now }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if dropsUserInput { return }
        super.rightMouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if isUserInputLocked, !isSynthesizing { return }
        super.scrollWheel(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isUserInputLocked, !isSynthesizing { return false }
        return super.performKeyEquivalent(with: event)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isUserInputLocked ? [] : super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isUserInputLocked ? false : super.performDragOperation(sender)
    }

    /// Set while `InputDriver` sends native events, so the lock lets them through.
    var isSynthesizing = false

    private func userInputLockChanged() {
        if isUserInputLocked, window?.firstResponder === self || (window?.firstResponder as? NSView)?.isDescendant(of: self) == true {
            window?.makeFirstResponder(nil)
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard !isUserInputLocked, onAskAboutSelection != nil else { return }
        let hasCopy = menu.items.contains { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }
        guard hasCopy else { return }
        let item = NSMenuItem(title: String(localized: "Ask Oak about Selection"), action: #selector(askOakAboutSelection(_:)), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }

    @objc private func askOakAboutSelection(_ sender: Any?) {
        onAskAboutSelection?()
    }
    #else
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches { lastUserInput = .now }
        return super.hitTest(point, with: event)
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard !isUserInputLocked, onAskAboutSelection != nil else { return }
        let action = UIAction(title: String(localized: "Ask Oak"), image: UIImage(systemName: "sparkle")) { [weak self] _ in
            self?.onAskAboutSelection?()
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [action])
        builder.insertSibling(menu, beforeMenu: .standardEdit)
    }

    private func userInputLockChanged() {
        isUserInteractionEnabled = !isUserInputLocked
        allowsLinkPreview = !isUserInputLocked
        if isUserInputLocked { endEditing(true) }
    }
    #endif
}
