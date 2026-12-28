import SwiftUI

struct BrowserScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TabbedBrowser()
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
        .onExitCommand {
            if app.omniboxEditing {
                app.endPromptEditing()
            } else if app.session.isRunning {
                app.session.stop()
            } else {
                app.session.finalAnswer = nil
            }
        }
        #endif
        .task {
            #if DEBUG
            DebugHarness.runIfRequested(app: app)
            ScreenshotStage.stageIfRequested(app: app)
            #endif
        }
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
