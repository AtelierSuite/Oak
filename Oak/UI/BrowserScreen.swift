import SwiftUI

/// The main screen: a full-screen web view with a bottom bar on iOS (#3) and a window
/// toolbar on macOS.
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app
    @State private var showTranscript = false
    @State private var bottomChromeHeight: CGFloat = 0

    var body: some View {
        content
        #if os(iOS)
        .onChange(of: bottomChromeHeight) { _, h in app.browser.setBottomObscuredInset(h) }
        #endif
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

private extension BrowserScreen {
    var webView: some View {
        WebViewContainer(engine: app.browser)
            .accessibilityIdentifier("webView")
            .overlay(alignment: .top) { LoadingBar(progress: app.browser.estimatedProgress,
                                                   isLoading: app.browser.isLoading) }
    }

    var answerCard: some View {
        AnswerCard(markdown: app.session.finalAnswer ?? "",
                   onShowSteps: { showTranscript = true },
                   onDismiss: { app.session.finalAnswer = nil })
    }

    #if os(iOS)
    var content: some View {
        ZStack(alignment: .bottom) {
            webView.ignoresSafeArea()

            ControlOverlay()

            VStack(spacing: 8) {
                if app.session.finalAnswer != nil {
                    answerCard.transition(.move(edge: .bottom).combined(with: .opacity))
                }
                BottomBar(showMenu: Bindable(app).isMenuPresented, showTranscript: $showTranscript)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: 720)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomChromeHeight = $0 }
            .animation(.snappy, value: app.session.finalAnswer)
        }
    }
    #else
    /// macOS: the prompt bar and menu live in the window toolbar; slash suggestions drop down
    /// under it, and the status line and answer float at the bottom of the page.
    var content: some View {
        ZStack {
            webView

            ControlOverlay()

            VStack(spacing: 6) {
                SlashAutocompleteHost()
            }
            .padding(.top, 8)
            .frame(maxWidth: 640)
            .frame(maxHeight: .infinity, alignment: .top)

            VStack(spacing: 8) {
                if app.session.finalAnswer != nil {
                    answerCard.transition(.move(edge: .bottom).combined(with: .opacity))
                }
                StatusLine(showTranscript: $showTranscript)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: 720)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.snappy, value: app.session.finalAnswer)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                PromptBar(inToolbar: true)
                    .frame(minWidth: 320, idealWidth: 560, maxWidth: 720)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { app.isMenuPresented = true } label: {
                    Label("Menu", systemImage: "ellipsis")
                }
                .help("Menu")
                .accessibilityIdentifier("menuButton")
            }
        }
        .navigationTitle(app.browser.title.isEmpty ? "Oak" : app.browser.title)
    }
    #endif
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
