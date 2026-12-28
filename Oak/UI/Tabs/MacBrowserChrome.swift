#if os(macOS)
import EnhancedNavigation
import SwiftUI

extension FocusedValues {
    @Entry var taskSidebar: Binding<Bool>?
}

struct TaskSidebarCommands: Commands {
    @FocusedValue(\.taskSidebar) private var sidebar

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            if let sidebar {
                Toggle("Task Details", isOn: sidebar)
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }
}

struct MacBrowserChrome<Content: View>: View {
    @Environment(AppModel.self) private var app
    @State private var showsTask = false
    @State private var windowWidth: CGFloat = 1100
    @State private var omniboxFrame = CGRect.zero
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if app.tabStore.tabs.count > 1 {
                MacTabStrip()
                Divider()
            }
            content()
                .clipped()
        }
        .frame(minWidth: 520, minHeight: 360)
        .overlay(alignment: .topLeading) {
            VStack(spacing: 8) {
                SlashAutocompleteHost(showsSuggestions: app.omniboxEditing)
            }
            .frame(maxWidth: omniboxFrame.width)
            .padding(.leading, omniboxFrame.minX)
            .padding([.top, .trailing], 8)
        }
        .inspector(isPresented: $showsTask) {
            MacTaskSidebar()
                .inspectorColumnWidth(min: 296, ideal: 344, max: 520)
        }
        .focusedSceneValue(\.taskSidebar, $showsTask)
        .toolbar(removing: .title)
        .toolbar { browserTools }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onTabSelectionChange(in: app.tabStore) { _, _ in app.endPromptEditing() }
        .onChange(of: app.session.isRunning || app.arbiter.state == .agent, initial: true) { _, running in
            if running { showsTask = true }
        }
        .onChange(of: app.session.finalAnswer) { _, answer in
            showsTask = answer != nil || app.session.isRunning
        }
        .onChange(of: app.session.pendingConfirmation) { _, confirmation in
            if confirmation != nil { showsTask = true }
        }
        .onChange(of: app.arbiter.state.isHandoff) { _, waiting in
            if waiting { showsTask = true }
        }
    }

    @ToolbarContentBuilder private var browserTools: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.backward") { Task { await app.browser.goBack() } }
                .disabled(!app.browser.canGoBack || app.session.isRunning)
                .accessibilityIdentifier("backButton")
            Button("Forward", systemImage: "chevron.forward") { Task { await app.browser.goForward() } }
                .disabled(!app.browser.canGoForward || app.session.isRunning)
                .accessibilityIdentifier("forwardButton")
        }
        ToolbarItem(placement: .principal) {
            omnibox
                .frame(width: min(540, max(266, windowWidth - 416)), height: 34)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { omniboxFrame = $0 }
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 8)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .primaryAction) {
            if let url = app.browser.url, url.scheme == "http" || url.scheme == "https" {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(app.session.isRunning)
                    .accessibilityIdentifier("shareButton")
            }
            Button("New Tab", systemImage: "plus", action: app.openNewTab)
                .disabled(!app.canChangeTabs)
                .accessibilityIdentifier("newTabButton")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Toggle("Task Details", systemImage: "sidebar.right", isOn: $showsTask)
                .help("Task Details")
                .accessibilityIdentifier("taskSidebarButton")
        }
    }

    private var omnibox: some View {
        HStack(spacing: 6) {
            if app.omniboxEditing {
                PromptBar(layout: .toolbar)
                    .onKeyPress(.escape) {
                        app.endPromptEditing()
                        return .handled
                    }
            } else {
                let tab = app.tabStore.selectedTab
                Button {
                    app.focusPrompt()
                } label: {
                    Text(tab.pageIdentity?.label ?? tab.root.url?.host() ?? String(localized: "New Tab"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 26)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("adaptive.omnibox.edit")
                Button("Reload", systemImage: "arrow.clockwise") { Task { await app.browser.reload() } }
                    .labelStyle(.iconOnly)
                    .frame(width: 20)
                    .disabled(app.session.isRunning)
                    .accessibilityIdentifier("reloadButton")
            }
        }
        .padding(.horizontal, app.omniboxEditing ? 6 : 10)
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adaptive.omnibox")
    }
}

private struct MacTabStrip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let store = app.tabStore
        GeometryReader { proxy in
            let width = max(136, (proxy.size.width - 16) / CGFloat(store.tabs.count))
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(store.tabs) { tab in
                            tabButton(tab, width: width)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.selectedTabID, initial: true) { _, id in scroll.scrollTo(id, anchor: .center) }
                .onChange(of: width) { scroll.scrollTo(store.selectedTabID, anchor: .center) }
            }
        }
        .frame(height: 30)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func tabButton(_ tab: NavigationTab<BrowserTabRoot, BrowserPageIdentity>, width: CGFloat) -> some View {
        let store = app.tabStore
        let selected = tab.id == store.selectedTabID
        return HStack(spacing: 6) {
            Button {
                store.select(tab.id)
            } label: {
                Text(tab.pageIdentity?.label ?? tab.root.url?.host() ?? String(localized: "New Tab"))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("adaptive.tab.\(tab.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected && store.canCloseTabs {
                Button(role: .close) { app.closeSelectedTab() }
                    .labelStyle(.iconOnly)
                    .help("Close Tab")
            }
        }
        .buttonStyle(.plain)
        .disabled(!app.canChangeTabs)
        .padding(.horizontal, 12)
        .frame(width: width, height: 30)
        .background(Color.primary.opacity(selected ? 0.09 : 0), in: .rect(cornerRadius: 9))
        .reorderableTab(id: tab.id, in: store)
        .id(tab.id)
    }
}
#endif
