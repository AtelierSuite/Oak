import SwiftUI

/// The prompt bar: text field and submit/stop button. Hosted in the window toolbar on
/// macOS (the toolbar draws the glass) and in `PromptBottomBar` on iOS.
struct PromptBar: View {
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var app = app
        // Bottom-aligned so the chip and Send stay on the last line as the field grows.
        HStack(alignment: .bottom, spacing: 8) {
            if let command = app.selectedCommand {
                CommandChip(name: command) { app.clearCommand() }
                    .frame(minHeight: Self.rowHeight)
            }
            TextField(app.selectedCommand == nil ? "Ask Oak or type / for skills" : "Arguments (optional)",
                      text: $app.promptText, axis: Self.axis)
                .textFieldStyle(.plain)
                .lineLimit(Self.lines)
                .padding(.vertical, Self.textVerticalPadding)
                .frame(minHeight: Self.rowHeight)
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
                BarActionButton(systemImage: "stop.circle.fill", label: "Stop", size: Self.actionSize,
                                action: { app.session.stop() })
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("stopButton")
            } else {
                BarActionButton(systemImage: "arrow.up.circle.fill", label: "Send", size: Self.actionSize,
                                action: submit)
                    .foregroundStyle(.tint)
                    .disabled(app.promptText.trimmingCharacters(in: .whitespaces).isEmpty && app.selectedCommand == nil)
                    .accessibilityIdentifier("submitButton")
            }
        }
        .padding(.vertical, Self.verticalInset)
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, Self.trailingInset)
        #if os(iOS)
        // A multi-line field inserts a newline on Return instead of calling onSubmit, so a
        // single typed newline means "submit". Pasted multi-line text keeps its newlines.
        .onChange(of: app.promptText) { old, new in
            guard new.count == old.count + 1, new.filter({ $0 == "\n" }).count > old.filter({ $0 == "\n" }).count
            else { return }
            app.promptText = old
            submit()
        }
        #endif
        .onChange(of: focused) { _, f in app.promptIsFocused = f }
        .onChange(of: app.promptFocusRequest) { _, _ in focused = true }
    }

    #if os(iOS)
    /// Send/stop fill most of the bar's height on iOS so they're easy to hit. The bar is 48pt
    /// tall on one line, so a 36pt button with 6pt insets sits the same distance from the
    /// bottom and right edges (and the top, until the text wraps).
    private static let actionSize: CGFloat = 36
    private static let trailingInset: CGFloat = 6
    private static let leadingInset: CGFloat = 16
    private static let verticalInset: CGFloat = 6
    /// One line of the bar's content: the Send button's height.
    private static let rowHeight: CGFloat = actionSize
    private static let textVerticalPadding: CGFloat = 4
    /// Wraps and grows up to four lines, then scrolls.
    private static let axis: Axis = .vertical
    private static let lines = 1...4
    #else
    private static let actionSize: CGFloat = 22
    private static let trailingInset: CGFloat = 8
    private static let leadingInset: CGFloat = 8
    private static let verticalInset: CGFloat = 0
    private static let rowHeight: CGFloat = actionSize
    private static let textVerticalPadding: CGFloat = 0
    /// Single line: the field sits in the window toolbar.
    private static let axis: Axis = .horizontal
    private static let lines = 1...1
    #endif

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

/// Send/Stop. Deliberately not a `Button`: a toolbar item containing a `Button` becomes that
/// button as a whole, so the text field beside it never gets its taps (and a disabled Send
/// swallows them all).
private struct BarActionButton: View {
    let systemImage: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemImage)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.circle)
            .onTapGesture(perform: action)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// One line of agent progress at the top of the page. Tapping it opens the transcript.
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
                    Image(systemName: "chevron.down")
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

/// Slash-command autocomplete next to the prompt bar (#13).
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("commandChip")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
