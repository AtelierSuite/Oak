import EnhancedNavigation
import Foundation

/// What a tab was last showing: an http(s) page, or nil for a new tab (the welcome page).
/// Agent result pages and other local pages come back as new tabs after a relaunch.
struct BrowserTabRoot: TabRoot {
    let url: URL?

    init(url: URL?) {
        let scheme = url?.scheme?.lowercased()
        self.url = scheme == "http" || scheme == "https" ? url : nil
    }

    static var newTabRoot: BrowserTabRoot { BrowserTabRoot(url: nil) }

    var persistenceToken: String { url?.absoluteString ?? "" }

    init?(persistenceToken: String) {
        self.init(url: URL(string: persistenceToken))
    }
}

/// A web tab never pushes SwiftUI pages: its history lives in the web view.
struct BrowserPageIdentity: TabPageIdentity {
    var title: String
    var url: String

    var pathToken: String? { nil }

    func names(_ other: BrowserPageIdentity) -> Bool { true }

    /// The card and strip label.
    var label: String {
        if !title.isEmpty { return title }
        if let host = URL(string: url)?.host() { return host }
        return String(localized: "New Tab")
    }
}

typealias BrowserTabStore = TabNavigationStore<BrowserTabRoot, BrowserPageIdentity>

extension BrowserTabStore {
    static func restoredForOak() -> BrowserTabStore {
        #if DEBUG && ATELIER_SCREENSHOTS
        let name = UUID().uuidString
        return .restored(configuration: TabStoreConfiguration(
            liveTabLimit: 3, persistenceKeyPrefix: name, snapshotDirectoryName: name
        ))
        #else
        .restored(configuration: TabStoreConfiguration(
            liveTabLimit: 3,
            persistenceKeyPrefix: "OakTabs",
            snapshotDirectoryName: "OakTabSnapshots"
        ))
        #endif
    }
}

/// Keeps the tab UI and `BrowserEngine`'s web views in step. The store owns the tab list; a
/// web view is created when its tab is first shown. Tabs the page or the agent open, switch to
/// or close in the engine show up in the store too.
@MainActor
final class BrowserTabSync: BrowserTabObserver {
    let store: BrowserTabStore
    let browser: BrowserEngine

    init(store: BrowserTabStore, browser: BrowserEngine) {
        self.store = store
        self.browser = browser
        browser.tabObserver = self
        store.onTabsClosed = { [weak self] ids in self?.storeClosedTabs(ids) }
        let selected = store.selectedTab
        browser.adoptInitialTab(key: selected.id, url: selected.root.url)
    }

    /// Creates the selected tab's web view if needed and makes it the one the agent acts on.
    func showSelectedTab() {
        let tab = store.selectedTab
        browser.materializeTab(key: tab.id, url: tab.root.url)
        browser.activateTab(key: tab.id)
    }

    func materialize(_ tabID: UUID) -> OakWebView? {
        guard let tab = store.tabs.first(where: { $0.id == tabID }) else { return nil }
        return browser.materializeTab(key: tab.id, url: tab.root.url)
    }

    private func storeClosedTabs(_ ids: [UUID]) {
        // The replacement first: the engine never closes its last web view.
        showSelectedTab()
        for id in ids { browser.closeTab(key: id) }
    }

    func browserOpenedTab(_ tab: OakWebView) {
        guard tab.tabKey == nil else { return }
        tab.tabKey = store.openTab(at: BrowserTabRoot(url: tab.url))
    }

    func browserClosedTab(_ tab: OakWebView) {
        guard let key = tab.tabKey, store.tabs.contains(where: { $0.id == key }) else { return }
        store.close(key)
    }

    func browserActivatedTab(_ tab: OakWebView) {
        guard let key = tab.tabKey, key != store.selectedTabID else { return }
        store.select(key)
    }

    func browserTabPageChanged(_ tab: OakWebView) {
        guard let key = tab.tabKey, let current = store.tabs.first(where: { $0.id == key }) else { return }
        let root = BrowserTabRoot(url: tab.url)
        if root.url != nil, current.root != root {
            store.updateTab(key) { $0.root = root }
        }
        let identity = BrowserPageIdentity(title: tab.title ?? "", url: tab.url?.absoluteString ?? "")
        store.setPageIdentity(identity, for: key)
        // The web view's history stands in as an overlay page, so the tab UI's own Back (the
        // iPad toolbar, ⌘[) goes back in the web view. Not while the agent has control.
        if tab.canGoBack, !browser.isUserInputLocked {
            let page = OverlayPage(id: key, identity: identity) { [weak browser] in
                Task { await browser?.goBack() }
            }
            store.setOverlayPage(page, id: key, for: key)
        } else if store.overlayPages[key] != nil {
            store.setOverlayPage(nil, id: key, for: key)
        }
    }
}
