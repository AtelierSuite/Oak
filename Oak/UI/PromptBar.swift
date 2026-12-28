import SwiftUI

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

    private var promptEntry: some View {
        @Bindable var app = app
        let canWrap = layout == .bar && hasChip && !app.promptText.isEmpty
        return PromptEntryLayout(rowHeight: canWrap ? metrics.rowHeight : nil) {
            if let command = app.selectedCommand {
                PromptChip(removeLabel: "Remove /\(command)", remove: app.clearCommand) {
                    Text(verbatim: "/\(command)")
                }
                .frame(minHeight: metrics.rowHeight)
                .layoutPriority(1)
                .accessibilityIdentifier("commandChip")
            } else if app.continuingNextPrompt && !app.session.isRunning {
                PromptChip(removeLabel: "Start a new task instead", remove: { app.continuingNextPrompt = false }) {
                    Label("Follow-up", systemImage: "arrow.turn.down.right")
                        .labelStyle(.titleAndIcon)
                }
                .frame(minHeight: metrics.rowHeight)
                .layoutPriority(1)
                .accessibilityIdentifier("followUpChip")
            }
            TextField(placeholder, text: $app.promptFieldText, axis: metrics.axis)
                .textFieldStyle(.plain)
                .lineLimit(metrics.lines)
                .padding(.vertical, metrics.textVerticalPadding)
                .frame(minWidth: hasChip ? 72 : nil, minHeight: metrics.rowHeight)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit { submit() }
                .accessibilityIdentifier("promptField")
                .onChange(of: app.promptFieldText) { if isActive { app.recognizeTypedCommand() } }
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
        }
    }

    var body: some View {
        HStack(alignment: layout == .toolbar ? .center : .bottom, spacing: 8) {
            promptEntry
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
        .padding(.leading, hasChip ? min(10, metrics.leadingInset) : metrics.leadingInset)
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
        case bar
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
        var rowHeight: CGFloat { max(28, actionSize) }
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
    private static let barMetrics = Metrics(actionSize: 22, trailingInset: 0, leadingInset: 4, verticalInset: 0,
                                            textVerticalPadding: 0, axis: .horizontal, lines: 1...1)
    private static let toolbarMetrics = barMetrics
    #endif

    private var hasChip: Bool {
        app.selectedCommand != nil || (app.continuingNextPrompt && !app.session.isRunning)
    }

    private var metrics: Metrics { layout == .toolbar ? Self.toolbarMetrics : Self.barMetrics }

    private func moveSelection(_ delta: Int) -> KeyPress.Result {
        let count = app.slashSuggestions.count
        guard count > 0 else { return .ignored }
        app.suggestionIndex = (app.suggestionIndex + delta + count) % count
        return .handled
    }

    private var placeholder: LocalizedStringKey {
        if app.selectedCommand != nil { return layout == .bar ? "Arguments" : "Arguments (optional)" }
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
            ForEach(Array(app.slashSuggestions.enumerated()), id: \.element.id) { i, s in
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

private struct PromptEntryLayout: Layout {
    let rowHeight: CGFloat?
    private let row = AnyLayout(HStackLayout(alignment: .bottom, spacing: 8))
    private let column = AnyLayout(VStackLayout(alignment: .leading, spacing: 0))

    typealias Cache = (row: AnyLayout.Cache, column: AnyLayout.Cache)

    func makeCache(subviews: Subviews) -> Cache {
        (row.makeCache(subviews: subviews), column.makeCache(subviews: subviews))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let size = row.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache.row)
        guard let rowHeight, size.height > rowHeight else { return size }
        return column.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache.column)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if let rowHeight, bounds.height > rowHeight {
            column.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache.column)
        } else {
            row.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache.row)
        }
    }
}

private struct PromptChip<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let removeLabel: LocalizedStringKey
    let remove: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2) {
            content()
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.85)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 22, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(removeLabel)
        }
        .font(.footnote.weight(.semibold))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
        .background(Color.accentColor.mix(with: colorScheme == .dark ? .white : .black, by: 0.5), in: .capsule)
        .accessibilityElement(children: .contain)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
