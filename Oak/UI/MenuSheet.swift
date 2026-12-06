import SwiftUI

/// The sheets opened from the tab overview (iOS) or the toolbar (macOS).
enum MenuSheet: String, Identifiable {
    case skills, settings
    var id: String { rawValue }
}

#if os(macOS)
/// Back, Forward and Reload in the window toolbar, locked while the agent has control.
struct BrowserNavigationButtons: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let locked = app.session.isRunning
        Button("Back", systemImage: "chevron.backward") { Task { await app.browser.goBack() } }
            .disabled(!app.browser.canGoBack || locked)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back")
        Button("Forward", systemImage: "chevron.forward") { Task { await app.browser.goForward() } }
            .disabled(!app.browser.canGoForward || locked)
            .keyboardShortcut("]", modifiers: .command)
            .help("Forward")
        Button("Reload", systemImage: "arrow.clockwise") { Task { await app.browser.reload() } }
            .disabled(locked)
            .keyboardShortcut("r", modifiers: .command)
            .help("Reload")
    }
}

/// Share, the page's tabs (popups open as tabs, #51) and Skills. Settings is in the app menu.
struct BrowserPageButtons: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let locked = app.session.isRunning
        if let url = app.browser.url, url.scheme == "https" || url.scheme == "http" {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(locked)
                .help("Share")
        }
        if app.browser.tabs.count > 1 {
            Menu {
                ForEach(app.browser.tabInfos, id: \.id) { tab in
                    Button {
                        app.browser.activateTab(id: tab.id)
                    } label: {
                        if tab.isActive {
                            Label(tab.title.isEmpty ? tab.url : tab.title, systemImage: "checkmark")
                        } else {
                            Text(tab.title.isEmpty ? tab.url : tab.title)
                        }
                    }
                }
                Divider()
                Button("Close Tab", systemImage: "xmark") {
                    app.browser.closeTab(id: app.browser.tabID(app.browser.webView))
                }
            } label: {
                Label("Tabs", systemImage: "square.on.square")
            }
            .disabled(locked)
            .help("Tabs")
        }
        Button("Skills", systemImage: "puzzlepiece.extension") { app.presentedSheet = .skills }
            .accessibilityIdentifier("skillsButton")
            .help("Skills")
    }
}
#endif

/// Skills or Settings, presented at the large detent only.
struct MenuSheetContent: View {
    @Environment(\.dismiss) private var dismiss
    let sheet: MenuSheet

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case .skills: SkillsSheet()
                case .settings: SettingsView()
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                        .accessibilityIdentifier("menuDone")
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.large])
        #else
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}
