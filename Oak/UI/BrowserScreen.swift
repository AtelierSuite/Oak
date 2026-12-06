import SwiftUI

/// The main screen: a full-screen web view with the prompt bar in a glass bottom bar on iOS
/// (#3) and in the window toolbar on macOS. Agent progress and controls sit in one top bar.
struct BrowserScreen: View {
    @Environment(AppModel.self) private var app
    @State private var showTranscript = false
    @Environment(\.layoutDirection) private var layoutDirection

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
                   onShowSteps: { showTranscript = true },
                   onDismiss: { app.session.finalAnswer = nil })
    }

    #if os(iOS)
    var content: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                webView.ignoresSafeArea()

                loadingBar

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
            // Everything the bars, status bar, home indicator and keyboard cover (the web view
            // itself ignores the safe area to draw under them).
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
                let ltr = layoutDirection == .leftToRight
                app.browser.setObscuredInsets(top: insets.top,
                                              left: ltr ? insets.leading : insets.trailing,
                                              bottom: insets.bottom,
                                              right: ltr ? insets.trailing : insets.leading)
            }
            .safeAreaBar(edge: .top) {
                AgentTopBar(showTranscript: $showTranscript,
                            padding: EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
            }
            // A bar inset rather than a .bottomBar toolbar: the system bar sizes a custom field
            // to fit and, on some devices/iOS versions, moved it into its overflow menu.
            .safeAreaBar(edge: .bottom) { PromptBottomBar() }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar(.hidden, for: .navigationBar)
        }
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
                AgentTopBar(showTranscript: $showTranscript)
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
            ToolbarItem(placement: .primaryAction) {
                BrowserMenu()
                    .help("Menu")
            }
        }
        .navigationTitle(app.browser.title.isEmpty ? "Oak" : app.browser.title)
    }
    #endif
}

#if os(iOS)
/// The iOS bottom bar: the prompt field takes whatever width the menu button leaves.
private struct PromptBottomBar: View {
    @Environment(AppModel.self) private var app
    /// Matches the height of a system bottom-bar capsule (the field's height on one line).
    static let height: CGFloat = 48
    static let keyboardGap: CGFloat = 8
    /// What `.buttonStyle(.glass)` adds around the ⋯ label, both sides together.
    static let menuButtonPadding: CGFloat = 15
    @State private var keyboardShown = false

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            // The field grows upward as text wraps; ⋯ stays level with its last line.
            HStack(alignment: .bottom, spacing: 12) {
                PromptBar()
                    .frame(maxWidth: .infinity, minHeight: Self.height)
                    // The text field only responds on its own line of text; a tap anywhere
                    // else in the capsule (insets, padding) focuses it too. Behind the bar's
                    // content so the field and Send keep their own taps.
                    .background {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { app.focusPrompt() }
                    }
                    // A capsule on one line, a rounded rectangle once the text wraps. Not
                    // .interactive(): interactive glass kept taking touches meant for the open
                    // ⋯ menu wherever its rows overlapped the capsule.
                    .glassEffect(.regular, in: .rect(cornerRadius: Self.height / 2))
                // The system glass button style; it pads the label, so the label is sized to
                // leave the whole circle at the bar's height.
                BrowserMenu(hitSize: Self.height - Self.menuButtonPadding)
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .tint(.primary)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 16)
        // Without the keyboard the home indicator inset spaces the bar from the bottom edge;
        // with it the bar would sit flush on the keys, so give it a little room.
        .padding(.bottom, keyboardShown ? Self.keyboardGap : 0)
        .frame(maxWidth: .infinity)
        // safeAreaBar only blurs SwiftUI scroll views; opt the web view's scroll view in.
        .scrollEdgeEffect(over: app.browser.webView.scrollView, edge: .bottom)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardShown = false
        }
    }
}
#endif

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
