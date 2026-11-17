import SwiftUI

@main
struct OakApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            BrowserScreen()
                .environment(app)
        }
        #if os(macOS)
        Settings {
            Text("Settings")
                .padding()
                .environment(app)
        }
        #endif
    }
}
