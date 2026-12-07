import SwiftUI

/// The main screen. On iOS and iPadOS, tabs (`TabbedBrowser`) each with the prompt bar in
/// their glass bottom bar (#3); on macOS, the prompt bar in the window toolbar. Agent progress
/// and controls sit in one top bar.
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app
    @State private var stepsExpanded = false
    @Environment(\.layoutDirection) private var layoutDirection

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
            #if os(macOS)
            if app.browser.url == nil { app.browser.loadWelcomePage() }
            #endif
            #if DEBUG
            DebugHarness.runIfRequested(app: app)
            ScreenshotStage.stageIfRequested(app: app)
            #endif
        }
    }
}

private extension BrowserScreen {
    var webView: some View {
        WebViewContainer(active: app.browser.webView)
            .accessibilityIdentifier("webView")
    }

    /// Pinned to the top of the visible page: under the top bar, not under the status bar.
    var loadingBar: some View {
        LoadingBar(progress: app.browser.estimatedProgress, isLoading: app.browser.isLoading)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    var answerCard: some View {
        AnswerCard(markdown: app.session.finalAnswer ?? "",
                   canFollowUp: !app.session.isRunning && !app.session.conversation.messages.isEmpty,
                   onFollowUp: { app.beginFollowUp() },
                   onShowSteps: { stepsExpanded = true },
                   onDismiss: { app.session.finalAnswer = nil })
    }

    #if os(iOS)
    var content: some View {
        TabbedBrowser()
    }
    #else
    /// macOS: the prompt bar and menu live in the window toolbar; agent progress and slash
    /// suggestions drop down under it, and the answer floats at the bottom of the page.
    var content: some View {
        ZStack {
            webView

            loadingBar

            ControlOverlay()

            VStack(spacing: 6) {
                AgentTopBar(isExpanded: $stepsExpanded)
                    .padding(.horizontal, 12)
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
            ToolbarItemGroup(placement: .navigation) {
                BrowserNavigationButtons()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                BrowserPageButtons()
            }
        }
        .navigationTitle(app.browser.title.isEmpty ? "Oak" : app.browser.title)
    }
    #endif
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
