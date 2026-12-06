import SwiftUI

/// The one bar at the top of the page for everything about the current task: what the agent is
/// doing (tap for the steps), Stop and Take over while it browses, and the "Your turn" banner
/// during a handoff. Hidden until the first task.
///
/// `ControlOverlay` only draws the glow and blocks the page; its controls live here so the top
/// of the screen never shows two stacked capsules.
struct AgentTopBar: View {
    @Environment(AppModel.self) private var app
    @Binding var showTranscript: Bool
    /// Space around the bar when it shows; none when it's hidden, so it adds no inset.
    var padding = EdgeInsets()
    @State private var confirmTakeOver = false

    var body: some View {
        Group {
            if case .handoff(let reason) = app.arbiter.state {
                HandoffBanner(reason: reason).padding(padding)
            } else if hasContent {
                statusBar.padding(padding)
            }
        }
        .animation(.snappy, value: app.arbiter.state)
        .animation(.snappy, value: isWorking)
        .confirmationDialog("Take over from Oak?", isPresented: $confirmTakeOver, titleVisibility: .visible) {
            Button("Stop Oak and take over", role: .destructive) { app.session.stop() }
            Button("Keep browsing", role: .cancel) {}
        } message: {
            Text("Oak will stop the current task and you'll have control of the page.")
        }
    }

    private var isWorking: Bool { app.session.isRunning || app.arbiter.state == .agent }

    private var hasContent: Bool {
        isWorking || !app.session.statusText.isEmpty || !app.session.transcript.isEmpty
    }

    private var title: String {
        let status = app.session.statusText
        if !status.isEmpty { return status }
        return isWorking ? "Oak is browsing" : "Show steps"
    }

    private var statusBar: some View {
        HStack(spacing: 0) {
            Button { showTranscript = true } label: {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Text(title)
                        .fontWeight(isWorking ? .semibold : .regular)
                        .foregroundStyle(isWorking ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isWorking, app.session.stepCount > 0 {
                        Text("\(app.session.stepCount)")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: .capsule)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 14)
                .padding(.trailing, isWorking ? 10 : 14)
                .frame(minHeight: Self.height)
                .contentShape(.rect)
            }
            .accessibilityHint("Shows the steps the agent took")
            .accessibilityIdentifier("statusText")

            if isWorking {
                Divider().frame(height: 18)
                Button("Stop") { app.session.stop() }
                    .fontWeight(.semibold)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .frame(minHeight: Self.height)
                    .contentShape(.rect)
                    .accessibilityIdentifier("overlayStop")
                if app.arbiter.state == .agent {
                    Button("Take over") { confirmTakeOver = true }
                        .padding(.trailing, 14)
                        .frame(minHeight: Self.height)
                        .contentShape(.rect)
                        .accessibilityIdentifier("takeOver")
                }
            }
        }
        .font(.subheadline)
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentPill")
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// Tall enough to tap Stop and Take over comfortably.
    private static let height: CGFloat = 40
}

/// "Your turn: {reason}" with Done and Cancel task, shown in the top bar during a handoff.
private struct HandoffBanner: View {
    @Environment(AppModel.self) private var app
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Your turn: ").bold() + Text(reason)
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
        .frame(maxWidth: 520, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("handoffBanner")
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
