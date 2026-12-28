import SwiftUI

#if os(macOS)
struct MacTaskSidebar: View {
    @Environment(AppModel.self) private var app

    private var isWorking: Bool { app.session.isRunning || app.arbiter.state == .agent }

    private var showsStatus: Bool {
        if case .error = app.session.phase { return false }
        return isWorking || !app.session.statusText.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let confirmation = app.session.pendingConfirmation {
                prompt {
                    ConfirmationBanner(confirmation: confirmation) { app.session.answerConfirmation($0) }
                }
            } else if case .handoff(let reason) = app.arbiter.state {
                prompt { HandoffBanner(reason: reason) }
            } else if showsStatus {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Text(app.session.statusText.isEmpty ? String(localized: "Oak is browsing") : app.session.statusText)
                        .font(.headline)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("statusText")
                    if app.arbiter.state == .agent {
                        TakeOverButton().fixedSize()
                    }
                }
                .padding(16)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("agentPill")
                Divider()
            }
            TranscriptList()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let answer = app.session.finalAnswer {
                AnswerCard(markdown: answer)
                    .padding(12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: app.session.finalAnswer)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("taskSidebar")
    }

    private func prompt(@ViewBuilder content: () -> some View) -> some View {
        let banner = content().padding(12)
        return ViewThatFits(in: .vertical) {
            banner.fixedSize(horizontal: false, vertical: true)
            ScrollView { banner }.frame(maxHeight: 300)
        }
        .layoutPriority(1)
    }
}
#else
/// The one bar at the top of the page for everything about the current task: what the agent is
/// doing (tap to expand the steps in place), Take over while it browses, the confirm_action prompt
/// and the "Your turn" banner during a handoff. Hidden until the first task.
///
/// `ControlOverlay` only draws the glow and blocks the page; its controls live here so the top
/// of the screen never shows two stacked capsules.
struct AgentTopBar: View {
    @Environment(AppModel.self) private var app
    @Binding var isExpanded: Bool
    /// Space around the bar when it shows; none when it's hidden, so it adds no inset.
    var padding = EdgeInsets()
    /// The height the page should leave clear: the whole bar, but only the header while the
    /// steps are expanded, so expanding floats over the page instead of pushing it down.
    var onInsetChange: (CGFloat) -> Void = { _ in }
    var maxStepsHeight: CGFloat = 420
    @State private var headerHeight: CGFloat = 0
    @State private var barHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if let confirmation = app.session.pendingConfirmation {
                ConfirmationBanner(confirmation: confirmation) { app.session.answerConfirmation($0) }
                    .padding(padding)
            } else if case .handoff(let reason) = app.arbiter.state {
                HandoffBanner(reason: reason).padding(padding)
            } else if hasContent {
                statusBar.padding(padding)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0; reportInset() }
        .onChange(of: headerHeight) { reportInset() }
        .onChange(of: showsExpandedSteps) { reportInset() }
        .animation(.snappy, value: app.arbiter.state)
        .animation(.snappy, value: app.session.pendingConfirmation)
        .animation(.snappy, value: isWorking)
        .animation(.snappy, value: isExpanded)
    }

    private var showsExpandedSteps: Bool {
        guard isExpanded, hasContent, app.session.pendingConfirmation == nil else { return false }
        if case .handoff = app.arbiter.state { return false }
        return true
    }

    private func reportInset() {
        onInsetChange(showsExpandedSteps ? padding.top + headerHeight + padding.bottom : barHeight)
    }

    private var isWorking: Bool { app.session.isRunning || app.arbiter.state == .agent }

    private var showsTakeOver: Bool { isWorking && app.arbiter.state == .agent }

    private var hasContent: Bool {
        isWorking || !app.session.statusText.isEmpty || !app.session.transcript.isEmpty || !app.session.plan.isEmpty
    }

    private var title: String {
        let status = app.session.statusText
        if !status.isEmpty { return status }
        return isWorking ? String(localized: "Oak is browsing") : (isExpanded ? String(localized: "Steps") : String(localized: "Show steps"))
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            if isExpanded {
                if !app.session.plan.isEmpty {
                    Divider().padding(.horizontal, 14)
                    PlanChecklistView(items: app.session.plan, isRunning: isWorking)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                if !app.session.transcript.isEmpty || app.session.plan.isEmpty {
                    Divider().padding(.horizontal, 14)
                    TranscriptList(maxHeight: maxStepsHeight)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(.rect(cornerRadius: isExpanded ? Self.expandedRadius : Self.height / 2))
        .glassEffect(.regular, in: .rect(cornerRadius: isExpanded ? Self.expandedRadius : Self.height / 2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentPill")
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .fontWeight(isWorking ? .semibold : .regular)
                        .foregroundStyle(isWorking ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Swap the words outright; a crossfade ghosts "Show steps" over "Steps".
                        .contentTransition(.identity)
                    PlanProgress(items: app.session.plan)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.leading, 14)
                .padding(.trailing, showsTakeOver ? 10 : 14)
                .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
                .contentShape(.rect)
            }
            .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps the agent took")
            .accessibilityIdentifier("statusText")

            if showsTakeOver {
                Divider().frame(height: 18)
                TakeOverButton()
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .frame(minHeight: Self.height)
                    .contentShape(.rect)
            }
        }
        .font(.subheadline)
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Tall enough to tap Take over comfortably.
    private static let height: CGFloat = 40
    private static let expandedRadius: CGFloat = 22
}
#endif

struct PlanProgress: View {
    let items: [PlanItem]

    var body: some View {
        if !items.isEmpty {
            let done = items.count { $0.status == .completed }
            Text(verbatim: "\(done)/\(items.count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
                .fixedSize()
                .accessibilityIdentifier("planProgress")
        }
    }
}

private struct TakeOverButton: View {
    @Environment(AppModel.self) private var app
    @State private var confirming = false

    var body: some View {
        Button("Take over") { confirming = true }
            .accessibilityIdentifier("takeOver")
            .confirmationDialog("Take over from Oak?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Stop Oak and take over", role: .destructive) { app.session.stop() }
                Button(role: .cancel) {}
            } message: {
                Text("Oak will stop the current task and you'll have control of the page.")
            }
    }
}

/// "Your turn: {reason}" with Done and Cancel task, shown in the top bar during a handoff.
private struct HandoffBanner: View {
    @Environment(AppModel.self) private var app
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("**Your turn:** \(reason)")
            } icon: {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            }
            .font(.subheadline)
            HStack {
                Button(role: .confirm) { app.arbiter.userTappedDone() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("handoffDone")
                Button("Cancel task", role: .destructive) { app.session.stop() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("handoffCancel")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("handoffBanner")
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// confirm_action (#15): what Oak is about to do, on which site, with Approve and Decline.
private struct ConfirmationBanner: View {
    let confirmation: AgentSession.ActionConfirmation
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Confirm this action").fontWeight(.semibold)
            } icon: {
                Image(systemName: "checkmark.shield.fill").foregroundStyle(.tint)
            }
            .font(.subheadline)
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
                Button("Approve") { decide(true) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("approveAction")
                Button("Decline", role: .cancel) { decide(false) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("declineAction")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("confirmationBanner")
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct PlanChecklistView: View {
    let items: [PlanItem]
    var isRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    statusIcon(for: item.status)
                        .frame(width: 16)
                    Text(item.text)
                        .font(.callout)
                        .fontWeight(item.status == .inProgress ? .medium : .regular)
                        .foregroundStyle(item.status == .completed ? .secondary : .primary)
                        .strikethrough(item.status == .completed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("planChecklist")
    }

    @ViewBuilder
    private func statusIcon(for status: PlanItem.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .inProgress:
            if isRunning {
                Image(systemName: "circle.dotted.circle")
                    .font(.footnote)
                    .foregroundStyle(.tint)
            } else {
                Image(systemName: "circle.inset.filled")
                    .font(.footnote)
                    .foregroundStyle(.tint)
            }
        case .pending:
            Image(systemName: "circle")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
    }
}
