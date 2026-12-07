import SwiftUI

/// Sheets for ask_user and secrets (#7). confirm_action shows in `AgentTopBar`.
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
