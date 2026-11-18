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
    /// Hosted in the macOS window toolbar: single line, and the toolbar draws the glass.
    var inToolbar = false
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

            if let command = app.selectedCommand {
                CommandChip(name: command) { app.clearCommand() }
            }
            TextField(app.selectedCommand == nil ? "Ask Oak or type / for skills" : "Arguments (optional)",
                      text: $app.promptText, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(inToolbar ? 1...1 : 1...4)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(submit)
                .disabled(app.session.isRunning)
                .accessibilityIdentifier("promptField")
                .onKeyPress(.upArrow) { moveSelection(-1) }
                .onKeyPress(.downArrow) { moveSelection(1) }
                .onKeyPress(.tab) {
                    guard let s = app.slashSuggestions[safe: app.suggestionIndex] else { return .ignored }
                    app.chooseSuggestion(s)
                    return .handled
                }
                .onKeyPress(.delete) {
                    // Backspace on an empty field removes the chip.
                    guard app.promptText.isEmpty, app.selectedCommand != nil else { return .ignored }
                    app.clearCommand()
                    return .handled
                }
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
                .disabled(app.promptText.trimmingCharacters(in: .whitespaces).isEmpty && app.selectedCommand == nil)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("submitButton")
            }
        }
        .modifier(PromptBarChrome(inToolbar: inToolbar))
        .onChange(of: focused) { _, f in app.promptIsFocused = f }
        .onChange(of: app.promptFocusRequest) { _, _ in focused = true }
    }

    private func moveSelection(_ delta: Int) -> KeyPress.Result {
        let count = app.slashSuggestions.count
        guard count > 0 else { return .ignored }
        app.suggestionIndex = (app.suggestionIndex + delta + count) % count
        return .handled
    }

    private func submit() {
        if let s = app.slashSuggestions[safe: app.suggestionIndex] {
            app.chooseSuggestion(s)
            return
        }
        let empty = app.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !empty || app.selectedCommand != nil else { return }
        app.submitPrompt()
        if !app.session.isRunning, app.promptError == nil { return }
        if app.promptError == nil { focused = false }
    }
}

/// Floating glass capsule on iOS; in the macOS toolbar the system supplies the background.
private struct PromptBarChrome: ViewModifier {
    let inToolbar: Bool

    func body(content: Content) -> some View {
        if inToolbar {
            content
                .padding(.horizontal, 8)
        } else {
            content
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        }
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
struct StatusLine: View {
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

/// Slash-command autocomplete above the bar (#13).
struct SlashAutocompleteHost: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let suggestions = app.slashSuggestions
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(suggestions.prefix(6).enumerated()), id: \.element.id) { i, s in
                    Button { app.chooseSuggestion(s) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: s.isBuiltin ? "command" : "puzzlepiece.extension")
                                .foregroundStyle(.tint)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("/" + s.name).font(.body.monospaced().weight(.medium))
                                    if let hint = s.hint { Text(hint).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                }
                                Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(i == app.suggestionIndex ? Color.accentColor.opacity(0.15) : .clear,
                                    in: .rect(cornerRadius: 10))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("suggestion-\(s.name)")
                }
            }
            .padding(6)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let error = app.promptError {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.red)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular, in: .capsule)
                .accessibilityIdentifier("promptError")
        }
    }
}

/// The selected command shown as a token in the prompt bar.
private struct CommandChip: View {
    let name: String
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text("/" + name).font(.callout.monospaced().weight(.semibold))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.caption)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove /\(name)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.18), in: .capsule)
        .foregroundStyle(.tint)
        .accessibilityIdentifier("commandChip")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
