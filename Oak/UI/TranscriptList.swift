import SwiftUI

/// The steps, tool calls and final answer (#3, #7), shown inside the expanded agent bar.
struct TranscriptList: View {
    @Environment(AppModel.self) private var app
    var maxHeight: CGFloat = 420

    var body: some View {
        if app.session.transcript.isEmpty {
            Text("No steps yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else {
            // Sized in the same layout pass as the bar, so opening reveals the list in place
            // rather than growing it after a measurement and scrolling it into position.
            ViewThatFits(in: .vertical) {
                rows(lazy: false)
                ScrollViewReader { proxy in
                    ScrollView { rows(lazy: true) }
                        .defaultScrollAnchor(.bottom)
                        .onChange(of: app.session.transcript.steps.count) { _, _ in
                            if let last = app.session.transcript.steps.last {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(last.id, anchor: .bottom)
                                }
                            }
                        }
                }
            }
            .frame(maxHeight: maxHeight)
        }
    }

    @ViewBuilder
    private func rows(lazy: Bool) -> some View {
        Group {
            if lazy {
                LazyVStack(alignment: .leading, spacing: 10) { rowContent }
            } else {
                VStack(alignment: .leading, spacing: 10) { rowContent }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var rowContent: some View {
        ForEach(app.session.transcript.steps) { step in
            TranscriptRow(step: step)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(step.id)
        }
        if let summary = usageSummary {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var usageSummary: String? {
        var parts: [String] = []
        if app.session.stepCount > 0 {
            parts.append(String(localized: "\(app.session.stepCount) steps"))
        }
        let u = app.session.usage
        if u.inputTokens > 0 || u.outputTokens > 0 {
            parts.append(String(localized: "\(u.inputTokens.formatted()) in · \(u.outputTokens.formatted()) out"))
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
                    if let p = step.provider { Text(verbatim: "· " + p.description) }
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
        case .handoff(let t), .notice(let t): Text(t)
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
