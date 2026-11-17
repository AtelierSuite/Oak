import SwiftUI

/// Sheets for ask_user and confirm_action (#7, #15).
struct AgentPromptSheets: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { app.session.pendingQuestion }, set: { if $0 == nil { app.session.answerQuestion(nil) } })) { q in
                QuestionSheet(question: q) { app.session.answerQuestion($0) }
            }
            .sheet(item: Binding(get: { app.secrets.pending }, set: { if $0 == nil && app.secrets.pending != nil { app.secrets.answer(nil) } })) { r in
                SecretSheet(request: r) { app.secrets.answer($0) }
            }
            .sheet(item: Binding(get: { app.session.pendingEscalation }, set: { if $0 == nil && app.session.pendingEscalation != nil { app.session.answerEscalation(.cancel) } })) { e in
                EscalationSheet(prompt: e) { app.session.answerEscalation($0) }
            }
            .sheet(item: Binding(get: { app.session.pendingConfirmation }, set: { if $0 == nil && app.session.pendingConfirmation != nil { app.session.answerConfirmation(false) } })) { c in
                ConfirmationSheet(confirmation: c) { app.session.answerConfirmation($0) }
            }
    }
}

private struct QuestionSheet: View {
    let question: AgentSession.UserQuestion
    let answer: (String?) -> Void
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(question.question).font(.headline)
                }
                if !question.choices.isEmpty {
                    Section("Choose") {
                        ForEach(question.choices, id: \.self) { choice in
                            Button(choice) { answer(choice) }
                        }
                    }
                }
                Section(question.choices.isEmpty ? "Answer" : "Or type an answer") {
                    TextField("Answer", text: $text, axis: .vertical)
                        .onSubmit { if !text.isEmpty { answer(text) } }
                        .accessibilityIdentifier("questionAnswer")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Oak asks")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { answer(nil) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { answer(text) }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ConfirmationSheet: View {
    let confirmation: AgentSession.ActionConfirmation
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Confirm this action", systemImage: "checkmark.shield")
                .font(.title3.bold())
            Text(confirmation.summary)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if !confirmation.host.isEmpty {
                Label(confirmation.host, systemImage: "globe")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text("Oak will only do exactly this. Decline if anything looks wrong.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("Decline", role: .cancel) { decide(false) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("declineAction")
                Spacer()
                Button("Approve") { decide(true) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("approveAction")
            }
        }
        .padding(24)
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }
}


/// "This task needs a more capable model" (#9, Ask first).
private struct EscalationSheet: View {
    let prompt: AgentSession.EscalationPrompt
    let answer: (ModelRouter.EscalationAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Continue with Claude?", systemImage: "arrow.triangle.swap")
                .font(.title3.bold())
            Text("This task needs a more capable model. \(prompt.reason)")
                .fixedSize(horizontal: false, vertical: true)
            Label("Page content will be sent to \(prompt.host).", systemImage: "network")
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(spacing: 8) {
                Button { answer(.once) } label: { Text("Continue once").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("escalateOnce")
                Button { answer(.always) } label: { Text("Always use Claude when needed").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button(role: .cancel) { answer(.cancel) } label: { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }
}
