import SwiftUI

@main
struct OakApp: App {
    @State private var app = AppModel()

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
        #endif
        .commands {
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
