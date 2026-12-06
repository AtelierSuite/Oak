import SwiftUI

/// The transcript sheet: steps, tool calls and the final answer (#3, #7).
struct TranscriptPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if app.session.transcript.isEmpty {
                    ContentUnavailableView("No steps yet", systemImage: "list.bullet.rectangle",
                                           description: Text("Ask Oak something to see what it does here."))
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(app.session.transcript.steps) { step in
                                TranscriptRow(step: step)
                                    .id(step.id)
                            }
                            if let summary = usageSummary {
                                Text(summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .listRowSeparator(.hidden)
                            }
                        }
                        .listStyle(.plain)
                        .onChange(of: app.session.transcript.steps.count) { _, _ in
                            if let last = app.session.transcript.steps.last {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(last.id, anchor: .bottom)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Steps")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
                if app.session.isRunning, app.session.activeProvider?.isApple == true {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Use Claude for this task", systemImage: "arrow.triangle.swap") {
                            app.session.requestClaude()
                        }
                        .accessibilityIdentifier("useClaude")
                    }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }

    private var usageSummary: String? {
        var parts: [String] = []
        if app.session.stepCount > 0 {
            parts.append("\(app.session.stepCount) \(app.session.stepCount == 1 ? "step" : "steps")")
        }
        let u = app.session.usage
        if u.inputTokens > 0 || u.outputTokens > 0 {
            parts.append("\(u.inputTokens.formatted()) in · \(u.outputTokens.formatted()) out")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct TranscriptRow: View {
    let step: TranscriptStep

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                content
                HStack(spacing: 6) {
                    Text(step.date, style: .time)
                    if let p = step.provider { Text("· \(p.description)") }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        switch step.kind {
        case .userPrompt(let t): Text(t).fontWeight(.semibold)
        case .thought(let t): Text(t).foregroundStyle(.secondary).italic()
        case .toolCall(let name, let input, let result, _):
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.callout.monospaced().weight(.medium))
                if !input.isEmpty { Text(input).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3) }
                if !result.isEmpty { Text(result).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
            }
        case .handoff(let t), .providerSwitch(let t), .notice(let t): Text(t)
        case .error(let t): Text(t).foregroundStyle(.red)
        case .answer(let t): Text(AnswerCard.render(t))
        }
    }

    private var icon: String {
        switch step.kind {
        case .userPrompt: "person.fill"
        case .thought: "brain"
        case .toolCall(_, _, _, let isError): isError ? "xmark.octagon" : "wrench.and.screwdriver"
        case .handoff: "hand.raised"
        case .providerSwitch: "arrow.triangle.swap"
        case .notice: "info.circle"
        case .error: "exclamationmark.triangle"
        case .answer: "sparkle"
        }
    }

    private var tint: Color {
        switch step.kind {
        case .error: .red
        case .toolCall(_, _, _, true): .red
        case .handoff: .orange
        case .answer: .accentColor
        default: .secondary
        }
    }
}
