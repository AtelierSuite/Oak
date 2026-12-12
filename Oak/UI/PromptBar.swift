import SwiftUI

/// The prompt bar: text field and submit/stop buttons. Hosted in the window toolbar on
/// macOS (the toolbar draws the glass) and in `PromptBottomBar` on iOS.
///
/// The field stays editable while the agent works: Send steers the running task, and
/// "Send After This Task" (long-press/right-click Send, or ⌥Return) queues a follow-up.
struct PromptBar: View {
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Bool
    /// False for the bars of tabs that aren't showing: every mounted tab has one, but only the
    /// selected tab's takes focus and submits.
    var isActive = true
    /// Shown in place of the disabled Send button while there's nothing to send.
    var idleAccessory: AnyView?
    var layout: Layout = .bar

    var body: some View {
        @Bindable var app = app
        // Bottom-aligned so the chip and Send stay on the last line as the field grows.
        HStack(alignment: .bottom, spacing: 8) {
            if let command = app.selectedCommand {
                CommandChip(name: command) { app.clearCommand() }
                    .frame(minHeight: metrics.rowHeight)
            } else if app.continuingNextPrompt && !app.session.isRunning {
                FollowUpChip { app.continuingNextPrompt = false }
                    .frame(minHeight: metrics.rowHeight)
            }
            TextField(placeholder, text: $app.promptText, axis: metrics.axis)
                .textFieldStyle(.plain)
                .lineLimit(metrics.lines)
                .padding(.vertical, metrics.textVerticalPadding)
                .frame(minHeight: metrics.rowHeight)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit { submit() }
                .accessibilityIdentifier("promptField")
                .onKeyPress(keys: [.return], phases: .down) { press in
                    // ⌥Return queues the prompt instead of steering the running task.
                    guard press.modifiers.contains(.option), app.session.isRunning else { return .ignored }
                    submit(queue: true)
                    return .handled
                }
                .onKeyPress(.upArrow) { moveSelection(-1) }
                .onKeyPress(.downArrow) { moveSelection(1) }
                .onKeyPress(.tab) {
                    guard let s = app.slashSuggestions[safe: app.suggestionIndex] else { return .ignored }
                    app.chooseSuggestion(s)
                    return .handled
                }
                .onKeyPress(.delete) {
                    // Backspace on an empty field removes the chip.
                    guard app.promptText.isEmpty else { return .ignored }
                    if app.selectedCommand != nil {
                        app.clearCommand()
                        return .handled
                    }
                    if app.continuingNextPrompt {
                        app.continuingNextPrompt = false
                        return .handled
                    }
                    return .ignored
                }
                #if os(iOS)
                .textInputAutocapitalization(.sentences)
                #endif

            if app.session.isRunning {
                if hasInput {
                    BarActionButton(systemImage: "arrow.up.circle.fill", label: "Send", size: metrics.actionSize,
                                    action: { submit() })
                        .foregroundStyle(.white, .tint)
                        .contextMenu {
                            if app.selectedCommand == nil {
                                Button("Send Now", systemImage: "arrow.up") { submit() }
                            }
                            Button("Send After This Task", systemImage: "clock") { submit(queue: true) }
                        }
                        .accessibilityHint(app.selectedCommand == nil
                                           ? "Tells Oak while it works. Long-press to send after this task."
                                           : "Runs after this task.")
                        .accessibilityAction(named: "Send After This Task") { submit(queue: true) }
                        .accessibilityIdentifier("submitButton")
                }
                BarActionButton(systemImage: "stop.circle.fill", label: "Stop", size: metrics.actionSize,
                                action: { app.session.stop() })
                    .foregroundStyle(.white, .red)
                    .accessibilityIdentifier("stopButton")
            } else if !hasInput, let idleAccessory {
                idleAccessory
                    .frame(width: metrics.actionSize, height: metrics.actionSize)
            } else {
                BarActionButton(systemImage: "arrow.up.circle.fill", label: "Send", size: metrics.actionSize,
                                action: { submit() })
                    .foregroundStyle(.white, .tint)
                    .disabled(!hasInput)
                    .accessibilityIdentifier("submitButton")
            }
            if layout == .toolbar {
                BarActionButton(systemImage: "xmark.circle.fill", label: "Cancel", size: metrics.actionSize,
                                action: { app.endPromptEditing() })
                    .foregroundStyle(.secondary, .quaternary)
                    .accessibilityIdentifier("cancelEditingButton")
            }
        }
        .padding(.vertical, metrics.verticalInset)
        .padding(.leading, metrics.leadingInset)
        .padding(.trailing, metrics.trailingInset)
        #if os(iOS)
        // A multi-line field inserts a newline on Return instead of calling onSubmit, so a
        // single typed newline means "submit". Pasted multi-line text keeps its newlines.
        .onChange(of: app.promptText) { old, new in
            guard isActive, new.count == old.count + 1, new.filter({ $0 == "\n" }).count > old.filter({ $0 == "\n" }).count
            else { return }
            app.promptText = old
            submit()
        }
        #endif
        .onChange(of: focused) { _, f in if isActive { app.promptIsFocused = f } }
        .onChange(of: app.promptFocusRequest) { _, _ in if isActive { focused = true } }
        .onChange(of: app.promptIsFocused) { _, f in if !f, focused { focused = false } }
        .onChange(of: isActive) { _, active in if !active { focused = false } }
        // The toolbar field only exists while editing, so it takes focus as it appears.
        .task {
            guard layout == .toolbar else { return }
            // Focus set while the toolbar is still settling its layout doesn't take; retry.
            for _ in 0..<10 where !focused {
                try? await Task.sleep(for: .milliseconds(100))
                focused = true
            }
        }
    }

    enum Layout {
        /// The iOS bottom bar (macOS: the window toolbar).
        case bar
        /// iPad: the single-line omnibox in the top toolbar, which draws its own capsule.
        case toolbar
    }

    struct Metrics {
        let actionSize: CGFloat
        let trailingInset: CGFloat
        let leadingInset: CGFloat
        let verticalInset: CGFloat
        let textVerticalPadding: CGFloat
        let axis: Axis
        let lines: ClosedRange<Int>
        /// One line of the bar's content: the Send button's height.
        var rowHeight: CGFloat { actionSize }
    }

    #if os(iOS)
    /// Send/stop fill most of the bar's height on iOS so they're easy to hit. The bar is 48pt
    /// tall on one line, so a 36pt button with 6pt insets sits the same distance from the
    /// bottom and right edges (and the top, until the text wraps). Wraps and grows up to four
    /// lines, then scrolls.
    private static let barMetrics = Metrics(actionSize: 36, trailingInset: 6, leadingInset: 16, verticalInset: 6,
                                            textVerticalPadding: 4, axis: .vertical, lines: 1...4)
    private static let toolbarMetrics = Metrics(actionSize: 28, trailingInset: 0, leadingInset: 0, verticalInset: 0,
                                                textVerticalPadding: 0, axis: .horizontal, lines: 1...1)
    #else
    /// Single line: the field sits in the window toolbar.
    private static let barMetrics = Metrics(actionSize: 22, trailingInset: 8, leadingInset: 8, verticalInset: 0,
                                            textVerticalPadding: 0, axis: .horizontal, lines: 1...1)
    private static let toolbarMetrics = barMetrics
    #endif

    private var metrics: Metrics { layout == .toolbar ? Self.toolbarMetrics : Self.barMetrics }

    private func moveSelection(_ delta: Int) -> KeyPress.Result {
        let count = app.slashSuggestions.count
        guard count > 0 else { return .ignored }
        app.suggestionIndex = (app.suggestionIndex + delta + count) % count
        return .handled
    }

    private var placeholder: LocalizedStringKey {
        if app.selectedCommand != nil { return "Arguments (optional)" }
        if app.session.isRunning { return "Tell Oak more, or queue a follow-up" }
        if app.continuingNextPrompt { return "Ask a follow-up…" }
        return "Ask Oak, enter a URL, or type /"
    }

    private var hasInput: Bool {
        !app.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || app.selectedCommand != nil
    }

    /// Sends the prompt. While the agent works, a plain prompt steers it; `queue` (or a
    /// command) runs it after the task instead.
    private func submit(queue: Bool = false) {
        if let s = app.slashSuggestions[safe: app.suggestionIndex] {
            app.chooseSuggestion(s)
            return
        }
        guard hasInput else { return }
        app.submitPrompt(queue: queue)
        if !app.session.isRunning, app.promptError == nil { return }
        if app.promptError == nil { focused = false }
    }
}

/// Send/Stop. Deliberately not a `Button`: a toolbar item containing a `Button` becomes that
/// button as a whole, so the text field beside it never gets its taps (and a disabled Send
/// swallows them all).
private struct BarActionButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let size: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemImage)
            .resizable()
            // Palette: the glyph (arrow/square) takes the first style, white, so it reads as a
            // solid disc on glass instead of a cut-out showing the page behind it.
            .symbolRenderingMode(.palette)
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

/// Slash-command autocomplete next to the prompt bar (#13), with messages waiting for the agent
/// and the prompt's error. On iPad the suggestions hang under the toolbar omnibox instead.
struct SlashAutocompleteHost: View {
    @Environment(AppModel.self) private var app
    var showsSuggestions = true

    var body: some View {
        if showsSuggestions, !app.slashSuggestions.isEmpty {
            SlashSuggestionList()
                .padding(6)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        PendingMessages()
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

/// The slash-command suggestion rows.
struct SlashSuggestionList: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(app.slashSuggestions.prefix(6).enumerated()), id: \.element.id) { i, s in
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
    }
}

/// Messages sent while the agent works: steering it hasn't read yet, and queued follow-ups.
private struct PendingMessages: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let steering = app.session.pendingSteering
        let queued = app.queuedPrompts
        if !steering.isEmpty || !queued.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(steering.enumerated()), id: \.offset) { _, message in
                    row(message, systemImage: "arrow.turn.down.right", caption: "Sending to Oak…")
                }
                ForEach(queued) { prompt in
                    HStack(spacing: 8) {
                        row(prompt.text, systemImage: "clock", caption: "After this task")
                        Button { app.removeQueuedPrompt(prompt.id) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove queued prompt")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("queuedPrompt")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func row(_ text: String, systemImage: String, caption: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(.callout).lineLimit(2)
                Text(caption).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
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

/// Indicator that the next prompt will continue the previous conversation.
private struct FollowUpChip: View {
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.turn.down.right").font(.caption2.weight(.semibold))
            Text("Follow-up").font(.caption.weight(.semibold))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.caption)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start a new task instead")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.18), in: .capsule)
        .foregroundStyle(.tint)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("followUpChip")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
