import EnhancedNavigation
import SwiftUI

/// Every tab is a web view (EnhancedNavigation). On iPhone each tab has a bottom bar with the
/// prompt as its omnibox; on iPad and Mac a Safari-style toolbar and tab strip sit at the top,
/// and the prompt opens in the toolbar's omnibox. iPhone and iPad have a tab overview that
/// zooms out of the page; Mac doesn't. The selected tab is the one the agent works in.
struct TabbedBrowser: View {
    @Environment(AppModel.self) private var app

    /// Matches `AdaptiveTabContainer`, which picks its wide layout by idiom.
    static var usesWideLayout: Bool {
        #if os(macOS)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    var body: some View {
        let store = app.tabStore
        Group {
            if Self.usesWideLayout {
                AdaptiveTabContainer(store: store, cardCornerRadius: TabSwitcherCardMetrics.cornerRadius) {
                    #if os(iOS)
                    BrowserTabOverview()
                    #endif
                } page: { _ in
                    tabs
                } tabLabel: { tab in
                    Text(tab.pageIdentity?.label ?? tab.root.url?.host() ?? String(localized: "New Tab"))
                }
                .tabOmniboxEditing(isEditing: Bindable(app).omniboxEditing) {
                    PromptBar(layout: .toolbar)
                }
                .tabOmniboxPopup(isPresented: !app.slashSuggestions.isEmpty, maxHeight: 360) {
                    SlashSuggestionList()
                        .padding(6)
                }
                #if os(macOS)
                // The tab strip is the way between tabs on Mac.
                .tabOverviewDisabled()
                // Up into the hidden title bar, beside the window controls.
                .ignoresSafeArea(.container, edges: .top)
                #endif
            } else {
                #if os(iOS)
                TabZoomContainer(store: store, cardCornerRadius: TabSwitcherCardMetrics.cornerRadius) {
                    BrowserTabOverview()
                } page: { _ in
                    tabs
                        // The bar adds the home indicator's inset itself; seen here too, it's
                        // counted twice.
                        .ignoresSafeArea(.container, edges: .bottom)
                }
                .ignoresSafeArea(.container, edges: .bottom)
                #endif
            }
        }
        .onTabSelectionChange(in: store) { _, newTabID in
            // The agent works in the selected tab: while it does, the tab strip and toolbar
            // (which don't know about it) can't move the selection away.
            if !app.canChangeTabs, let agentTab = app.browser.webView.tabKey, agentTab != newTabID {
                store.select(agentTab)
                return
            }
            app.attachTabs().showSelectedTab()
        }
        .onAppear { app.attachTabs().showSelectedTab() }
    }

    private var tabs: some View {
        LiveTabStack(store: app.tabStore) { tab in
            BrowserTabPage(tabID: tab.id)
        }
    }
}

#if os(iOS)
/// The tab overview, with Skills and Settings in its top bar.
private struct BrowserTabOverview: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TabSwitcher(store: app.tabStore, placeholderIcon: .systemImage("globe"),
                    rebuildingPath: { _, _ in false }) { tab in
            Text(tab.pageIdentity?.label ?? tab.root.url?.host() ?? String(localized: "New Tab"))
                .lineLimit(1)
        } topTrailingItem: {
            HStack(spacing: 4) {
                Button("History", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") { app.presentedSheet = .history }
                    .accessibilityIdentifier("historyButton")
                Button("Skills", systemImage: "puzzlepiece.extension") { app.presentedSheet = .skills }
                    .accessibilityIdentifier("skillsButton")
                Button("Settings", systemImage: "gearshape") { app.presentedSheet = .settings }
                    .accessibilityIdentifier("settingsButton")
            }
            .labelStyle(.iconOnly)
        }
    }
}
#endif

/// One tab: its web view under the agent's top bar, with the tab's bottom bar on iPhone. On iPad
/// the page's items (Forward, Reload, Share) go to the top toolbar instead.
private struct BrowserTabPage: View {
    @Environment(AppModel.self) private var app
    let tabID: UUID

    var body: some View {
        let stack = NavigationStack(path: app.tabStore.pathBinding(for: tabID)) {
            BrowserTabContent(tabID: tabID)
        }
        #if os(iOS)
        if TabbedBrowser.usesWideLayout {
            stack.registersTabBarItems(for: tabID, in: app.tabStore)
        } else {
            stack.tabBottomBar(for: tabID, in: app.tabStore) { items in
                BrowserBottomBar(tabID: tabID, items: items)
            }
        }
        #else
        stack.registersTabBarItems(for: tabID, in: app.tabStore)
        #endif
    }
}

private struct BrowserTabContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var stepsExpanded = false
    @State private var topBarInset: CGFloat = 0
    @State private var pageHeight: CGFloat = 0
    let tabID: UUID

    var body: some View {
        let webView = app.browser.tab(forKey: tabID)
        // The tab the agent and the browser state (progress, dialogs, answer) belong to.
        let isActive = webView != nil && app.browser.webView === webView
        ZStack(alignment: .bottom) {
            Group {
                if let webView {
                    WebViewContainer(active: webView)
                        .accessibilityIdentifier("webView")
                } else {
                    #if os(iOS)
                    Color(uiColor: .systemBackground)
                    #else
                    Color(nsColor: .windowBackgroundColor)
                    #endif
                }
            }
            .ignoresSafeArea()

            if isActive, app.promptIsFocused {
                // A tap on the page ends editing, as in Safari.
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture { app.endPromptEditing() }
                    .accessibilityHidden(true)
            }

            if isActive {
                LoadingBar(progress: app.browser.estimatedProgress, isLoading: app.browser.isLoading)
                    .frame(maxHeight: .infinity, alignment: .top)

                ControlOverlay()

                VStack(spacing: 8) {
                    SlashAutocompleteHost(showsSuggestions: !TabbedBrowser.usesWideLayout)
                    if app.session.finalAnswer != nil {
                        let completedRecord = !app.session.isRunning ? app.session.lastRecord.flatMap { $0.succeeded ? $0 : nil } : nil
                        AnswerCard(markdown: app.session.finalAnswer ?? "",
                                   canFollowUp: !app.session.isRunning && !app.session.conversation.messages.isEmpty,
                                   onFollowUp: { app.beginFollowUp() },
                                   onShowSteps: { stepsExpanded = true },
                                   onSaveAsSkill: completedRecord.map { record in { app.saveAsSkill(record) } },
                                   onDismiss: { app.session.finalAnswer = nil })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: 720)
                .animation(.snappy, value: app.session.finalAnswer)
            }
        }
        // Everything the bars, status bar, home indicator and keyboard cover (the web view
        // itself ignores the safe area to draw under them).
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
            guard isActive else { return }
            let ltr = layoutDirection == .leftToRight
            app.browser.setObscuredInsets(top: insets.top,
                                          left: ltr ? insets.leading : insets.trailing,
                                          bottom: insets.bottom,
                                          right: ltr ? insets.trailing : insets.leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
        // The bar floats over the page; only its collapsed height insets the page, so expanding
        // the steps never moves or re-insets the web view.
        .safeAreaBar(edge: .top) {
            if isActive {
                Color.clear.frame(height: topBarInset)
            }
        }
        .overlay(alignment: .top) {
            if isActive {
                AgentTopBar(isExpanded: $stepsExpanded,
                            padding: EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16),
                            onInsetChange: { topBarInset = $0 },
                            maxStepsHeight: min(420, max(120, pageHeight - 16)))
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
        .tabOmniboxAccessory(isEnabled: shareURL(webView) != nil) {
            if let url = shareURL(webView) {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(app.session.isRunning)
                    .accessibilityIdentifier("shareButton")
            }
        }
        .tabBottomBarItem(.leading, isEnabled: TabbedBrowser.usesWideLayout) {
            Button("Forward", systemImage: "chevron.forward") { Task { await app.browser.goForward() } }
                .disabled(!isActive || !app.browser.canGoForward || app.session.isRunning)
                .accessibilityIdentifier("forwardButton")
        }
        .tabBottomBarItem(.trailing, isEnabled: TabbedBrowser.usesWideLayout) {
            Button("Reload", systemImage: "arrow.clockwise") { Task { await app.browser.reload() } }
                .disabled(!isActive || app.session.isRunning)
                .accessibilityIdentifier("reloadButton")
        }
        .tabPage(pathToken: String?.none)
        .task(id: tabID) { app.attachTabs().materialize(tabID) }
    }

    private func shareURL(_ webView: OakWebView?) -> URL? {
        guard let url = webView?.url, url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

#if os(iOS)
/// A tab's bar: Back (hold for Forward and Reload), the prompt field as the omnibox (swipe it
/// to change tabs, or up for the overview), and Tabs (hold for New Tab and Close Tab). While
/// the field is being edited it takes the whole bar.
private struct BrowserBottomBar: View {
    @Environment(AppModel.self) private var app
    let tabID: UUID
    let items: TabBottomBarItems
    @State private var keyboardShown = false

    private static let height = TabBottomBarMetrics.itemHeight
    private static let horizontalInset: CGFloat = 16
    private static let keyboardGap: CGFloat = 14

    var body: some View {
        let isSelected = app.tabStore.selectedTabID == tabID
        let isEditing = isSelected && app.promptIsFocused
        let backSlotWidth = Self.height + TabBottomBarMetrics.itemSpacing
        // The field grows upward as text wraps; the buttons stay level with its last line.
        HStack(alignment: .bottom, spacing: TabBottomBarMetrics.itemSpacing) {
            ZStack(alignment: .bottomLeading) {
                if !isEditing {
                    backButton(isSelected: isSelected)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
                AnimatableLeadingInset(leading: isEditing ? 0 : backSlotWidth) {
                    omnibox(isSelected: isSelected, isEditing: isEditing)
                }
            }
            trailingButton(isEditing: isEditing)
        }
        .animation(.snappy(duration: 0.3), value: isEditing)
        .frame(maxWidth: 640)
        .padding(.horizontal, Self.horizontalInset - TabBottomBarMetrics.horizontalInset)
        .padding(.bottom, keyboardShown ? Self.keyboardGap : 0)
        .frame(maxWidth: .infinity)
        .modifier(WebScrollEdge(webView: app.browser.tab(forKey: tabID)))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            withAnimation(.easeOut(duration: duration)) { keyboardShown = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            withAnimation(.easeOut(duration: duration)) { keyboardShown = false }
        }
    }

    private func omnibox(isSelected: Bool, isEditing: Bool) -> some View {
        PromptBar(isActive: isSelected,
                  idleAccessory: items.hasOmniboxAccessory && !isEditing ? AnyView(items.omniboxAccessory) : nil)
            .frame(maxWidth: .infinity, minHeight: Self.height)
            // The text field only responds on its own line of text; a tap anywhere else in
            // the capsule focuses it too. Behind the content so the field and Send keep theirs.
            .background {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { app.focusPrompt() }
            }
            // A capsule on one line, a rounded rectangle once the text wraps. Not interactive:
            // interactive glass takes touches meant for menus that open over it.
            .glassEffect(.regular, in: .rect(cornerRadius: Self.height / 2))
            .tabSwitchingGesture(for: tabID, in: app.tabStore, isEnabled: !isEditing && app.canChangeTabs)
    }

    private func trailingButton(isEditing: Bool) -> some View {
        ZStack {
            if isEditing {
                cancelEditingButton
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                tabsButton
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: Self.height, height: Self.height)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    private func backButton(isSelected: Bool) -> some View {
        let locked = app.session.isRunning || !isSelected
        return Menu {
            Button("Forward", systemImage: "chevron.forward") { Task { await app.browser.goForward() } }
                .disabled(!app.browser.canGoForward || locked)
            Button("Reload", systemImage: "arrow.clockwise") { Task { await app.browser.reload() } }
                .disabled(locked)
        } label: {
            Image(systemName: "chevron.backward")
                .frame(width: Self.height, height: Self.height)
                .contentShape(.circle)
        } primaryAction: {
            Task { await app.browser.goBack() }
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .font(.system(size: TabBottomBarMetrics.symbolSize, weight: .medium))
        .foregroundStyle(.primary)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(locked || !app.browser.canGoBack)
        .accessibilityLabel("Back")
        .accessibilityIdentifier("backButton")
    }

    private var tabsButton: some View {
        Menu {
            Button("New Tab", systemImage: "plus.square.on.square") { app.openNewTab() }
            Button("History", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") { app.presentedSheet = .history }
            Button("Close Tab", systemImage: "xmark", role: .destructive) { app.closeSelectedTab() }
                .disabled(!app.tabStore.canCloseTabs)
        } label: {
            TabCountLabel(count: app.tabStore.tabs.count)
                .frame(width: Self.height, height: Self.height)
                .contentShape(.circle)
        } primaryAction: {
            app.toggleTabOverview()
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(!app.canChangeTabs)
        .accessibilityLabel("Tabs")
        .accessibilityIdentifier("tabsButton")
    }

    private var cancelEditingButton: some View {
        Button {
            app.endPromptEditing()
        } label: {
            Image(systemName: "xmark")
                .frame(width: Self.height, height: Self.height)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .font(.system(size: TabBottomBarMetrics.symbolSize, weight: .medium))
        .foregroundStyle(.primary)
        .accessibilityLabel("Cancel")
        .accessibilityIdentifier("cancelEditingButton")
    }
}

private struct TabCountLabel: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 13, weight: .bold))
            .minimumScaleFactor(0.6)
            .frame(width: 24, height: 24)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(lineWidth: 1.8)
            }
    }
}

private struct AnimatableLeadingInset<Content: View>: View, Animatable {
    var leading: CGFloat
    let content: Content

    init(leading: CGFloat, @ViewBuilder content: () -> Content) {
        self.leading = leading
        self.content = content()
    }

    nonisolated var animatableData: CGFloat {
        get { leading }
        set { leading = newValue }
    }

    var body: some View {
        content
            .padding(.leading, leading)
            .animation(nil, value: leading)
    }
}

/// `safeAreaBar` only blurs SwiftUI scroll views; opt the tab's web view in.
private struct WebScrollEdge: ViewModifier {
    let webView: OakWebView?

    func body(content: Content) -> some View {
        if let webView {
            content.scrollEdgeEffect(over: webView.scrollView, edge: .bottom)
        } else {
            content
        }
    }
}
#endif
