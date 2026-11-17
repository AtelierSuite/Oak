import SwiftUI

/// The main screen: a full-screen web view with a bottom bar (#3).
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app
    @State private var showTranscript = false
    @State private var bottomChromeHeight: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            WebViewContainer(engine: app.browser)
                .ignoresSafeArea()
                .accessibilityIdentifier("webView")
                .overlay(alignment: .top) { LoadingBar(progress: app.browser.estimatedProgress,
                                                       isLoading: app.browser.isLoading) }

            ControlOverlay()

            VStack(spacing: 8) {
                if let answer = app.session.finalAnswer {
                    AnswerCard(markdown: answer,
                               onShowSteps: { showTranscript = true },
                               onDismiss: { app.session.finalAnswer = nil })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                BottomBar(showMenu: Bindable(app).isMenuPresented, showTranscript: $showTranscript)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 720)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomChromeHeight = $0 }
            .animation(.snappy, value: app.session.finalAnswer)
        }
        .onChange(of: bottomChromeHeight) { _, h in app.browser.setBottomObscuredInset(h) }
        .sheet(isPresented: $showTranscript) {
            TranscriptPanel()
                .environment(app)
        }
        .sheet(isPresented: Bindable(app).isMenuPresented) {
            MenuSheet()
                .environment(app)
        }
        .modifier(AgentPromptSheets())
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            let skills = urls.filter { ["md", "markdown", "zip"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath }
            skills.forEach(app.importSkill)
            return !skills.isEmpty
        }
        #endif
        .onExitCommandIfAvailable { if app.session.isRunning { app.session.stop() } }
        .task {
            if app.browser.url == nil { app.browser.loadWelcomePage() }
            #if DEBUG
            DebugHarness.runIfRequested(app: app)
            #endif
        }
    }
}

/// A thin progress bar at the top of the web view while a page loads.
private struct LoadingBar: View {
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
