import SwiftUI

/// Visual affordances and input blocking for `ControlArbiter` states (#6).
///
/// - `.agent`: a transparent layer captures every touch/click/scroll, plus an animated glowing
///   border and a pill "Oak is browsing · Stop", and a Take over button.
/// - `.handoff`: a banner "Your turn: {reason}" with Done and Cancel task; the border changes
///   colour and the page is interactive.
struct ControlOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.arbiter.state {
        case .user:
            EmptyView()
        case .agent:
            AgentLockLayer()
        case .handoff(let reason):
            HandoffLayer(reason: reason)
        }
    }
}

private struct AgentLockLayer: View {
    @Environment(AppModel.self) private var app
    @State private var confirmTakeOver = false
    @FocusState private var holdsFocus: Bool

    var body: some View {
        ZStack(alignment: .top) {
            // Captures all touches, clicks and scrolls aimed at the page.
            Color.clear
                .contentShape(.rect)
                .onTapGesture {}
                .gesture(DragGesture(minimumDistance: 0))
                .accessibilityHidden(true)
                .ignoresSafeArea()
                #if os(macOS)
                // Becomes first responder so keystrokes don't reach the page.
                .focusable()
                .focusEffectDisabled()
                .focused($holdsFocus)
                .onKeyPress { _ in .handled }
                .onAppear { holdsFocus = true }
                #endif

            GlowBorder(color: .accentColor)

            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Oak is browsing")
                    .font(.subheadline.weight(.semibold))
                Divider().frame(height: 16)
                Button("Stop") { app.session.stop() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("overlayStop")
                Button("Take over") { confirmTakeOver = true }
                    .font(.subheadline)
                    .accessibilityIdentifier("takeOver")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agentPill")
        }
        .confirmationDialog("Take over from Oak?", isPresented: $confirmTakeOver, titleVisibility: .visible) {
            Button("Stop Oak and take over", role: .destructive) { app.session.stop() }
            Button("Keep browsing", role: .cancel) {}
        } message: {
            Text("Oak will stop the current task and you'll have control of the page.")
        }
    }
}

private struct HandoffLayer: View {
    @Environment(AppModel.self) private var app
    let reason: String

    var body: some View {
        ZStack(alignment: .top) {
            GlowBorder(color: .orange).allowsHitTesting(false)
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
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("handoffBanner")
        }
    }
}

/// A soft glowing border around the web view, concentric with the window/display corners;
/// static when Reduce Motion is on.
struct GlowBorder: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        // No hard line: two blurred strokes (a wide haze and a tighter core) fade inward from
        // the display edge. ConcentricRectangle follows the display's corner radius; it isn't
        // insettable, so each stroke is centred on the edge and its outer half falls off-screen.
        let intensity = reduceMotion ? 0.8 : (phase ? 1.0 : 0.55)
        ZStack {
            ConcentricRectangle()
                .stroke(color.opacity(0.7 * intensity), lineWidth: 40)
                .blur(radius: 24)
            ConcentricRectangle()
                .stroke(color.opacity(0.9 * intensity), lineWidth: 12)
                .blur(radius: 6)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { phase = true }
        }
        .accessibilityHidden(true)
    }
}
