import SwiftUI

@main
struct OakApp: App {
    #if DEBUG && ATELIER_SCREENSHOTS
    @State private var app = ScreenshotStage.makeApp()
    #else
    @State private var app = AppModel()
    #endif

    #if os(macOS)
    init() {
        #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
        ScreenshotWindow.listen()
        #endif
        // Oak's own tab strip holds the tabs; AppKit's window tabs (and their overview) would
        // be a second set.
        NSWindow.allowsAutomaticWindowTabbing = false
    }
    #endif

    var body: some Scene {
        WindowGroup {
            BrowserScreen()
                .environment(app)
                .onOpenURL { url in
                    if url.isFileURL { app.importSkill(from: url) }
                }
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 780)
        // The tab toolbar is drawn in the content, beside the window controls, as on iPad.
        .windowStyle(.hiddenTitleBar)
        #endif
        .commands {
            #if os(macOS)
            CommandGroup(after: .appSettings) {
                Button("Skills…") { app.presentedSheet = .skills }
                Button("Task History…") { app.presentedSheet = .history }
                    .keyboardShortcut("y", modifiers: .command)
            }
            #else
            CommandGroup(after: .toolbar) {
                Button("Task History…") { app.presentedSheet = .history }
                    .keyboardShortcut("y", modifiers: .command)
            }
            #endif
            CommandGroup(after: .newItem) {
                Button("New Tab") { app.openNewTab() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("Close Tab") { app.closeSelectedTab() }
                    .keyboardShortcut("w", modifiers: .command)
                #if os(iOS)
                Button(app.tabStore.isShowingTabSwitcher ? "Hide All Tabs" : "Show All Tabs") { app.toggleTabOverview() }
                    .keyboardShortcut("\\", modifiers: [.command, .shift])
                #endif
                Button("Show Previous Tab") { app.selectAdjacentTab(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("Show Next Tab") { app.selectAdjacentTab(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                let locked = app.session.isRunning
                Button("Back") { Task { await app.browser.goBack() } }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(locked || !app.browser.canGoBack)
                Button("Forward") { Task { await app.browser.goForward() } }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(locked || !app.browser.canGoForward)
                Button("Reload Page") { Task { await app.browser.reload() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(locked)
            }
            CommandGroup(after: .textEditing) {
                Button("Focus Prompt Bar") { app.focusPrompt() }
                    .keyboardShortcut("l", modifiers: .command)
                Button("Stop Agent") { app.session.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!app.session.isRunning)
            }
        }
        #if os(macOS)
        Settings {
            NavigationStack {
                SettingsView()
            }
            .frame(minWidth: 480, minHeight: 420)
            .environment(app)
        }
        #endif
    }
}
