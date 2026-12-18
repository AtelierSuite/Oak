import SwiftUI

/// The small glyph at the start of the prompt bar: idle, working (animated), waiting, error.
/// When a provider is active it also shows which model is running (#9).
struct StatusGlyph: View {
    let phase: AgentSession.Phase
    var provider: ProviderID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            glyph
            if let provider, phase != .idle {
                Text(verbatim: String(provider.description.prefix(1)))
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2)
                    .background(provider.isApple ? Color.gray : (provider == .openAI ? Color.green : Color.orange), in: .circle)
                    .offset(x: 4, y: 4)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var glyph: some View {
        switch phase {
        case .idle:
            Image(systemName: "sparkle").foregroundStyle(.tint)
        case .working:
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
        case .waitingForUser:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private var label: String {
        switch phase {
        case .idle: return String(localized: "Idle")
        case .working:
            if let provider { return String(localized: "Oak is working, using \(provider.description)") }
            return String(localized: "Oak is working")
        case .waitingForUser: return String(localized: "Waiting for you")
        case .error(let m): return String(localized: "Error: \(m)")
        }
    }
}
