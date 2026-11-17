import SwiftUI

/// The bottom bar: prompt bar + menu button, with a one-line status under it (#3).
/// On iOS it collapses into a slim pill while the page scrolls down, like Safari.
struct BottomBar: View {
    @Environment(AppModel.self) private var app
    @Binding var showMenu: Bool
    @Binding var showTranscript: Bool

    private var collapsed: Bool {
        app.browser.isScrollingDown && !app.session.isRunning && !app.promptIsFocused
    }

    var body: some View {
        Group {
            if collapsed {
                CollapsedPill()
                    .onTapGesture { withAnimation(.snappy) { app.browser.resetScrollCollapse() } }
                    .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
            } else {
                VStack(spacing: 6) {
                    SlashAutocompleteHost()
                    HStack(spacing: 8) {
                        PromptBar()
                        MenuButton(showMenu: $showMenu)
                    }
                    StatusLine(showTranscript: $showTranscript)
                }
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: collapsed)
    }
}

/// The slim pill shown while scrolling: the current host or the agent status.
private struct CollapsedPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 6) {
            StatusGlyph(phase: app.session.phase)
                .font(.caption)
            Text(app.browser.url?.host() ?? "Oak")
                .font(.footnote.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the prompt bar")
        .accessibilityIdentifier("collapsedPill")
    }
}

/// The prompt bar: status glyph, text field, and submit/stop button.
struct PromptBar: View {
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Bool
    @State private var showURL = false

    var body: some View {
        @Bindable var app = app
        HStack(alignment: .center, spacing: 8) {
            StatusGlyph(phase: app.session.phase, provider: app.session.activeProvider)
                .font(.body)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
                .onLongPressGesture { showURL = true }
                .popover(isPresented: $showURL) { CurrentURLPopover() }
                .accessibilityIdentifier("statusGlyph")

            TextField("Ask Oak or type / for skills", text: $app.promptText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(submit)
                .disabled(app.session.isRunning)
                .accessibilityIdentifier("promptField")
                #if os(iOS)
                .textInputAutocapitalization(.sentences)
                #endif

            if app.session.isRunning {
                Button(role: .cancel) { app.session.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .keyboardShortcut(".", modifiers: .command)
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("stopButton")
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .disabled(app.promptText.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("submitButton")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .onChange(of: focused) { _, f in app.promptIsFocused = f }
        .onChange(of: app.promptFocusRequest) { _, _ in focused = true }
    }

    private func submit() {
        let text = app.promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !app.session.isRunning else { return }
        app.promptText = ""
        focused = false
        app.session.start(prompt: text)
    }
}

/// The menu (⋯) button.
private struct MenuButton: View {
    @Binding var showMenu: Bool

    var body: some View {
        Button { showMenu = true } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Menu")
        .accessibilityIdentifier("menuButton")
    }
}

/// One line of agent progress under the bar. Tapping it opens the transcript.
private struct StatusLine: View {
    @Environment(AppModel.self) private var app
    @Binding var showTranscript: Bool

    var body: some View {
        if !app.session.statusText.isEmpty || !app.session.transcript.isEmpty {
            Button { showTranscript = true } label: {
                HStack(spacing: 4) {
                    Text(app.session.statusText.isEmpty ? "Show steps" : app.session.statusText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up")
                        .font(.caption2)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the steps the agent took")
            .accessibilityIdentifier("statusText")
        }
    }
}

/// Shows the current URL with a copy button (long-press on the status glyph).
private struct CurrentURLPopover: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let url = app.browser.url?.absoluteString ?? "about:blank"
        VStack(alignment: .leading, spacing: 8) {
            Text(app.browser.title.isEmpty ? "Current page" : app.browser.title)
                .font(.headline)
                .lineLimit(2)
            Text(url)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .lineLimit(4)
            Button("Copy URL", systemImage: "doc.on.doc") { Clipboard.copy(url) }
        }
        .padding()
        .frame(maxWidth: 360)
        .presentationCompactAdaptation(.popover)
    }
}

/// Hook for slash-command autocomplete (#13).
struct SlashAutocompleteHost: View {
    var body: some View { EmptyView() }
}
