import SwiftUI

/// The main screen: a full-screen web view with a bottom bar (#3).
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "leaf")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Oak")
                .font(.largeTitle.bold())
            Text("Agentic browser. Coming soon.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("placeholder")
    }
}
