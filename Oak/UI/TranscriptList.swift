import SwiftUI

struct TranscriptList: View {
    @Environment(AppModel.self) private var app
    var maxHeight: CGFloat = 420

    var body: some View {
        if app.session.transcript.isEmpty && app.session.plan.isEmpty {
            Text("No steps yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else {
            #if os(macOS)
            scrollingRows
            #else
            // Sized in the same layout pass as the bar, so opening reveals the list in place
            // rather than growing it after a measurement and scrolling it into position.
            ViewThatFits(in: .vertical) {
                rows(lazy: false)
                scrollingRows
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            #endif
        }
    }

    private var scrollingRows: some View {
        ScrollViewReader { proxy in
            ScrollView { rows(lazy: true) }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                .onChange(of: steps.last?.id) { _, id in
                    if let id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                }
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
        #if os(macOS)
        if !app.session.plan.isEmpty {
            HStack {
                Text("Plan").font(.headline)
                Spacer()
                PlanProgress(items: app.session.plan)
            }
            PlanChecklistView(items: app.session.plan, isRunning: app.session.isRunning)
            if !app.session.transcript.isEmpty { Divider() }
        }
        if !app.session.transcript.isEmpty {
            Text("Steps").font(.headline)
        }
        #endif
        ForEach(steps) { step in
            #if os(macOS)
            TranscriptStepRow(step: step).sidebarRow
            #else
            TranscriptStepRow(step: step)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(step.id)
            #endif
        }
        if let summary = usageSummary {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var steps: [TranscriptStep] {
        #if os(macOS)
        var rows = app.session.transcript.steps
        let hasAnswer = app.session.finalAnswer != nil
        let handoff = app.arbiter.state.isHandoff
        guard hasAnswer || handoff else { return rows }
        if let pinned = rows.lastIndex(where: { step in
            switch step.kind {
            case .answer, .error: hasAnswer
            case .handoff: handoff
            default: false
            }
        }) {
            rows.remove(at: pinned)
        }
        return rows
        #else
        app.session.transcript.steps
        #endif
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

struct TranscriptStepRow: View {
    let step: TranscriptStep

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                content
                Text(step.date, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    #if os(macOS)
    fileprivate var sidebarRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch step.kind {
            case .toolCall(let name, let input, let result, let isError):
                ToolDisclosure(name: name, input: input, result: result, isError: isError)
                    .padding(.leading, 3)
            default:
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .frame(width: 14)
                Group {
                    if case .thought(let text) = step.kind {
                        Text(text).foregroundStyle(.primary.opacity(0.8))
                    } else {
                        content
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            Text(step.date, style: .time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary.opacity(0.65))
                .fixedSize()
        }
        .padding(.vertical, 3)
        .id(step.id)
    }
    #endif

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

#if os(macOS)
private struct ToolDisclosure: View {
    @Environment(AppModel.self) private var app
    let name: String
    let input: String
    let result: String
    let isError: Bool
    @State private var expanded = false

    private var summary: String {
        if result == "…", app.session.isRunning, !app.session.statusText.isEmpty { return app.session.statusText }
        return result.isEmpty || result == "…" ? name : result
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.semibold)
                if !input.isEmpty { Text(input) }
            }
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: .rect(cornerRadius: 8))
        } label: {
            Text(summary)
                .foregroundStyle(isError ? Color.red : .primary)
                .lineLimit(expanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
        }
    }
}
#endif
