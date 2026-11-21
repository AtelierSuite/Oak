import SwiftUI

/// The sheets the ⋯ menu opens.
enum MenuSheet: String, Identifiable {
    case skills, settings
    var id: String { rawValue }
}

/// The ⋯ menu (#3): page actions (locked while the agent has control), then Skills and Settings.
struct BrowserMenu: View {
    @Environment(AppModel.self) private var app
    /// When set, the label fills a circle of this diameter and all of it is tappable. Sizing
    /// has to happen inside the label: a frame or content shape applied to the `Menu` itself
    /// doesn't widen what it responds to, leaving only the glyph tappable.
    var hitSize: CGFloat?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        Menu {
            let locked = app.session.isRunning
            Section {
                ControlGroup {
                    Button("Back", systemImage: "chevron.backward") { Task { await app.browser.goBack() } }
                        .disabled(!app.browser.canGoBack || locked)
                    Button("Forward", systemImage: "chevron.forward") { Task { await app.browser.goForward() } }
                        .disabled(!app.browser.canGoForward || locked)
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await app.browser.reload() } }
                        .disabled(locked)
                }
                .controlGroupStyle(.compactMenu)
                if let url = app.browser.url, url.scheme == "https" || url.scheme == "http" {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                        .disabled(locked)
                } else {
                    Button("Share", systemImage: "square.and.arrow.up") {}
                        .disabled(true)
                }
            }
            if app.browser.tabs.count > 1 {
                Section("Tabs") {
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
                        .disabled(locked)
                    }
                    Button("Close Tab", systemImage: "xmark") {
                        app.browser.closeTab(id: app.browser.tabID(app.browser.webView))
                    }
                    .disabled(locked)
                }
            }
            Section {
                Button("Skills", systemImage: "puzzlepiece.extension") { app.presentedSheet = .skills }
                Button("Settings", systemImage: "gearshape") {
                    #if os(macOS)
                    openSettings()
                    #else
                    app.presentedSheet = .settings
                    #endif
                }
            }
        } label: {
            if let hitSize {
                Label("Menu", systemImage: "ellipsis")
                    .frame(width: hitSize, height: hitSize)
                    .contentShape(.circle)
            } else {
                Label("Menu", systemImage: "ellipsis")
            }
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("menuButton")
    }
}

/// Skills or Settings, presented from the menu at the large detent only.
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
