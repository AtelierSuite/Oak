import SwiftUI

struct HistorySheet: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var toDelete: TaskRecord?

    var body: some View {
        let items = app.history.filtered(query: query)
        List {
            if app.history.records.isEmpty {
                ContentUnavailableView(
                    "No Task History",
                    systemImage: "clock",
                    description: Text("Finished tasks appear here so you can review, re-run, or save them as a skill.")
                )
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("historyEmptyState")
            } else if items.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(items) { record in
                    NavigationLink {
                        HistoryDetailView(record: record)
                    } label: {
                        HistoryRow(record: record)
                    }
                    .accessibilityIdentifier("historyRow-\(record.id.uuidString)")
                    .swipeActions(edge: .leading) {
                        Button("Re-run", systemImage: "arrow.clockwise") { app.rerunTask(record) }
                            .tint(.accentColor)
                            .disabled(app.session.isRunning)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", role: .destructive) { toDelete = record }
                    }
                    .contextMenu {
                        Button("Re-run", systemImage: "arrow.clockwise") { app.rerunTask(record) }
                            .disabled(app.session.isRunning)
                        Button("Save as Skill", systemImage: "puzzlepiece.extension") { app.saveAsSkill(record) }
                        Button("Delete", systemImage: "trash", role: .destructive) { toDelete = record }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search tasks")
        .navigationTitle("History")
        .confirmationDialog(
            "Delete this task from history?",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let record = toDelete { app.history.delete(id: record.id) }
                toDelete = nil
            }
            Button(role: .cancel) { toDelete = nil }
        }
    }
}

private struct HistoryRow: View {
    let record: TaskRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: record.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(record.succeeded ? .green : .orange)
                Text(record.prompt)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
            }
            if let answer = record.finalAnswer, !answer.isEmpty {
                Text(AnswerCard.render(answer))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Text(record.finishedAt.formatted(date: .abbreviated, time: .shortened))
                    .lineLimit(1)
                if let host = record.visitedHosts.first {
                    HStack(spacing: 3) {
                        Image(systemName: "globe")
                        Text(record.visitedHosts.count > 1 ? "\(host) +\(record.visitedHosts.count - 1)" : host)
                    }
                    .lineLimit(1)
                }
                if let model = record.modelName, !model.isEmpty {
                    Text(model).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let record: TaskRecord
    @State private var confirmDelete = false
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button("Re-run Task", systemImage: "arrow.clockwise") {
                    app.rerunTask(record)
                }
                .disabled(app.session.isRunning)
                .accessibilityIdentifier("rerunHistoryTask")

                Button("Save as Skill", systemImage: "puzzlepiece.extension") {
                    app.saveAsSkill(record)
                }
                .accessibilityIdentifier("saveHistoryAsSkill")
            }

            Section("Prompt") {
                Text(record.prompt)
                    .textSelection(.enabled)
            }

            if let answer = record.finalAnswer, !answer.isEmpty {
                Section {
                    Text(AnswerCard.render(answer))
                        .textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy Answer", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        Clipboard.copy(answer)
                        copied = true
                    }
                } header: {
                    Text("Answer")
                }
            }

            if !record.plan.isEmpty {
                Section("Plan") {
                    PlanChecklistView(items: record.plan)
                }
            }

            if !record.notes.isEmpty {
                Section("Notes") {
                    ForEach(Array(record.notes.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.callout)
                    }
                }
            }

            Section("Details") {
                LabeledContent("Finished", value: record.finishedAt.formatted(date: .abbreviated, time: .shortened))
                if let model = record.modelName, !model.isEmpty {
                    LabeledContent("Model", value: model)
                }
                if record.stepCount > 0 {
                    LabeledContent("Steps", value: "\(record.stepCount)")
                }
                if !record.visitedHosts.isEmpty {
                    LabeledContent("Sites", value: record.visitedHosts.joined(separator: ", "))
                }
            }

            if !record.steps.isEmpty {
                Section("Transcript") {
                    ForEach(record.steps) { step in
                        TranscriptStepRow(step: step)
                    }
                }
            }

            Section {
                Button("Delete from History", systemImage: "trash", role: .destructive) {
                    confirmDelete = true
                }
                .accessibilityIdentifier("deleteHistoryTask")
            }
        }
        .navigationTitle("Task Details")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("Delete this task from history?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                app.history.delete(id: record.id)
                dismiss()
            }
            Button(role: .cancel) {}
        }
    }
}
