import SwiftUI

/// The main screen: a full-screen web view with the prompt bar in the bottom toolbar on iOS
/// (#3) and in the window toolbar on macOS. Agent progress sits at the top.
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app
    @State private var showTranscript = false
    #if os(iOS)
    @State private var screenWidth: CGFloat = 0
    #endif

    var body: some View {
        content
        .sheet(isPresented: $showTranscript) {
            TranscriptPanel()
                .environment(app)
        }
        .sheet(item: Bindable(app).presentedSheet) { sheet in
            MenuSheetContent(sheet: sheet)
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
    /// Width taken by the menu button, the spacer between items and the bar's side margins.
    static let bottomBarReserved: CGFloat = 112

    var content: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                webView.ignoresSafeArea()

                ControlOverlay()

                VStack(spacing: 8) {
                    SlashAutocompleteHost()
                    if app.session.finalAnswer != nil {
                        answerCard.transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: 720)
                .animation(.snappy, value: app.session.finalAnswer)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: {
                app.browser.setBottomObscuredInset($0)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
            .safeAreaBar(edge: .top) {
                StatusLine(showTranscript: $showTranscript)
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity)
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    // Bottom-bar items size to fit, so give the field the room the menu
                    // button and margins leave.
                    PromptBar()
                        .frame(width: min(max(screenWidth - Self.bottomBarReserved, 160), 640))
                }
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    BrowserMenu()
                }
            }
        }
    }
    #else
    /// macOS: the prompt bar and menu live in the window toolbar; agent progress and slash
    /// suggestions drop down under it, and the answer floats at the bottom of the page.
    var content: some View {
        ZStack {
            webView

            ControlOverlay()

            VStack(spacing: 6) {
                StatusLine(showTranscript: $showTranscript)
                SlashAutocompleteHost()
            }
            .padding(.top, 8)
            .frame(maxWidth: 640)
            .frame(maxHeight: .infinity, alignment: .top)

            VStack {
                if app.session.finalAnswer != nil {
                    answerCard.transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: 720)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.snappy, value: app.session.finalAnswer)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                PromptBar()
                    .frame(minWidth: 320, idealWidth: 560, maxWidth: 720)
            }
            ToolbarItem(placement: .primaryAction) {
                BrowserMenu()
                    .help("Menu")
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
