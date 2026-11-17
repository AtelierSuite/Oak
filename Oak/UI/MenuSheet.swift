import SwiftUI

/// The sheet behind the ⋯ button: Skills, Settings and simple browser actions (#3).
struct MenuSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        SkillsSheet()
                    } label: {
                        Label("Skills", systemImage: "puzzlepiece.extension")
                    }
                    .accessibilityIdentifier("menuSkills")
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("menuSettings")
                }

                Section("Page") {
                    let locked = app.session.isRunning
                    Button("Back", systemImage: "chevron.backward") { run { await app.browser.goBack() } }
                        .disabled(!app.browser.canGoBack || locked)
                    Button("Forward", systemImage: "chevron.forward") { run { await app.browser.goForward() } }
                        .disabled(!app.browser.canGoForward || locked)
                    Button("Reload", systemImage: "arrow.clockwise") { run { await app.browser.reload() } }
                        .disabled(locked)
                    if let url = app.browser.url, url.scheme == "https" || url.scheme == "http" {
                        ShareLink(item: url) { Label("Share Page", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .navigationTitle("Oak")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        dismiss()
        Task { await action() }
    }
}

/// Placeholder until #13.
struct SkillsSheet: View {
    var body: some View {
        ContentUnavailableView("No skills yet", systemImage: "puzzlepiece.extension",
                               description: Text("Skill import arrives soon."))
            .navigationTitle("Skills")
    }
}
