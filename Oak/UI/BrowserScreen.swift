import SwiftUI

/// The main screen: tabs (`TabbedBrowser`), with the prompt bar in each tab's glass bottom bar
/// on iPhone (#3) and in the toolbar's omnibox on iPad and Mac. Agent progress and controls sit
/// in one top bar.
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        content
        .sheet(item: Bindable(app).presentedSheet) { sheet in
            MenuSheetContent(sheet: sheet)
                .environment(app)
        }
        .modifier(AgentPromptSheets())
        #if DEBUG
        .screenshotAppearance()
        #endif
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            let skills = urls.filter { ["md", "markdown", "zip"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath }
            skills.forEach(app.importSkill)
            return !skills.isEmpty
        }
        #endif
        .onExitCommandIfAvailable { if app.session.isRunning { app.session.stop() } }
        .task {
            #if DEBUG
            DebugHarness.runIfRequested(app: app)
            ScreenshotStage.stageIfRequested(app: app)
            #endif
        }
    }
}

private extension BrowserScreen {
    var content: some View {
        TabbedBrowser()
    }
}

/// A thin progress bar at the top of the web view while a page loads.
struct LoadingBar: View {
    let progress: Double
    let isLoading: Bool

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(.tint)
                .frame(width: geo.size.width * progress, height: 2)
                .opacity(isLoading && progress < 1 ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: progress)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

private extension View {
    @ViewBuilder
    func onExitCommandIfAvailable(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: action)
        #else
        self
        #endif
    }
}
