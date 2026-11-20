import SwiftUI

/// Visual affordances and input blocking for `ControlArbiter` states (#6).
///
/// - `.agent`: a transparent layer captures every touch/click/scroll, plus an animated glowing
///   border.
/// - `.handoff`: the border changes colour and the page is interactive.
///
/// Their controls (Stop, Take over, the "Your turn" banner) live in `AgentTopBar`.
struct ControlOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.arbiter.state {
        case .user:
            EmptyView()
        case .agent:
            AgentLockLayer()
        case .handoff:
            GlowBorder(color: .orange)
        }
    }
}

private struct AgentLockLayer: View {
    @FocusState private var holdsFocus: Bool

    var body: some View {
        ZStack {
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
