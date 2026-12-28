import SwiftUI

struct AnswerCard: View {
    @Environment(AppModel.self) private var app
    let markdown: String
    var onShowSteps: (() -> Void)?
    @State private var copied = false
    @State private var canPullDown = true
    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.22))) private var slide = CGSize.zero
    #if os(macOS)
    @FocusState private var focused: Bool
    #endif

    var body: some View {
        let answer = ScrollView {
            Text(Self.render(markdown))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollPhaseChange { _, phase, context in
            if phase == .tracking || phase == .idle {
                canPullDown = context.geometry.contentOffset.y <= -context.geometry.contentInsets.top + 1
            }
        }
        .frame(maxHeight: 260)

        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .vertical) {
                answer.fixedSize(horizontal: false, vertical: true)
                answer
            }

            ViewThatFits(in: .horizontal) {
                actions(saveStyle: .titleOnly)
                actions(saveStyle: .iconOnly).labelStyle(.titleOnly)
                actions(saveStyle: .iconOnly).labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(.primary)
            .font(.footnote.weight(.medium))
            .lineLimit(1)
            #if os(macOS)
            .contentShape(.rect)
            .simultaneousGesture(dismissGesture(allowDown: true))
            #endif
        }
        .padding(14)
        .padding(.top, 4)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .contentShape(.rect(cornerRadius: 20))
        #if os(iOS)
        .simultaneousGesture(dismissGesture(allowDown: canPullDown))
        #else
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of: app.omniboxEditing, initial: true) { _, editing in
            if !editing { focused = true }
        }
        .onExitCommand(perform: onDismiss)
        .contextMenu {
            Button("Dismiss answer", action: onDismiss)
        }
        #endif
        .overlay(alignment: .top) {
            Capsule()
                .fill(.tertiary)
                .frame(width: 32, height: 4)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .gesture(dismissGesture(allowDown: true))
                .accessibilityHidden(true)
        }
        .offset(slide)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answerCard")
        .accessibilityAction(.escape, onDismiss)
        .accessibilityAction(named: "Dismiss answer", onDismiss)
    }

    private func actions(saveStyle: some LabelStyle) -> some View {
        HStack(spacing: 8) {
            if !app.session.isRunning && !app.session.conversation.messages.isEmpty {
                Button("Follow up", systemImage: "arrow.turn.down.right", action: app.beginFollowUp)
                    .accessibilityIdentifier("followUp")
            }
            if let onShowSteps {
                Button("Show steps", systemImage: "list.bullet", action: onShowSteps)
                    .accessibilityIdentifier("showSteps")
            }
            if !app.session.isRunning, let record = app.session.lastRecord, record.succeeded {
                Button("Save as skill", systemImage: "puzzlepiece.extension") { app.saveAsSkill(record) }
                    .labelStyle(saveStyle)
                    .help("Save as skill")
                    .accessibilityIdentifier("saveAsSkill")
            }
            Spacer(minLength: 0)
            Button(action: copyAnswer) {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(minWidth: 16)
            }
            .labelStyle(.iconOnly)
            .help("Copy answer")
            .accessibilityLabel(copied ? "Copied" : "Copy answer")
            .accessibilityIdentifier("copyAnswer")
        }
    }

    private func onDismiss() {
        app.session.finalAnswer = nil
    }

    private func slideOffset(for translation: CGSize, allowDown: Bool) -> CGSize {
        if abs(translation.width) > abs(translation.height) {
            return CGSize(width: translation.width, height: 0)
        }
        return CGSize(width: 0, height: allowDown ? max(0, translation.height) : 0)
    }

    private func dismissGesture(allowDown: Bool) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($slide) { value, offset, _ in
                offset = slideOffset(for: value.translation, allowDown: allowDown)
            }
            .onEnded { value in
                let offset = slideOffset(for: value.translation, allowDown: allowDown)
                let distance = max(abs(offset.width), offset.height)
                let predicted = value.predictedEndTranslation
                let projected = offset.width == 0 ? predicted.height : abs(predicted.width)
                if distance >= 72 || (distance >= 24 && projected >= 120) {
                    onDismiss()
                }
            }
    }

    private func copyAnswer() {
        Clipboard.copy(markdown)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    static func render(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}
