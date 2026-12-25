import SwiftUI

/// The agent's final answer, shown above the bottom bar (#3).
struct AnswerCard: View {
    let markdown: String
    let canFollowUp: Bool
    let onFollowUp: () -> Void
    let onShowSteps: () -> Void
    var onSaveAsSkill: (() -> Void)?
    let onDismiss: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Label("Oak", systemImage: "sparkle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                Spacer()
                Button(action: copyAnswer) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                        .foregroundStyle(copied ? .green : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy answer")
                .accessibilityIdentifier("copyAnswer")
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .padding(6)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss answer")
                .accessibilityIdentifier("dismissAnswer")
            }
            ScrollView {
                Text(Self.render(markdown))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                if canFollowUp {
                    Button(action: onFollowUp) {
                        Label("Follow up", systemImage: "arrow.turn.down.right")
                    }
                    .font(.footnote.weight(.medium))
                    .accessibilityIdentifier("followUp")
                }
                Button("Show steps", action: onShowSteps)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("showSteps")
                if let onSaveAsSkill {
                    Button("Save as skill", action: onSaveAsSkill)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("saveAsSkill")
                }
                Spacer()
            }
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answerCard")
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
