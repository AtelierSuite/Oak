import Foundation

/// Picks the model for a task and decides when to escalate from Apple to Claude (#9).
@MainActor
final class ModelRouter {
    enum Reason: Equatable {
        case primaryUnavailable(String)
        case contextOverflow
        case noProgress(String)
        case guardrail
        case skillRequiresClaude
        case userRequested

        var explanation: String {
            switch self {
            case .primaryUnavailable(let r): "Apple Intelligence isn't available: \(r)"
            case .contextOverflow: "The page and task are too large for Apple's on-device model."
            case .noProgress(let r): "Apple's model isn't making progress (\(r))."
            case .guardrail: "Apple's model declined to continue."
            case .skillRequiresClaude: "This skill asks for Claude."
            case .userRequested: "You asked to use Claude."
            }
        }

        /// Explicit user choices don't need a confirmation.
        var isExplicit: Bool { self == .skillRequiresClaude || self == .userRequested }
    }

    enum Decision: Equatable {
        case useClaude
        case stop(String)
    }

    struct Selection {
        var provider: (any AgentModelProvider)?
        var notice: String?
        var error: String?
        var escalation: Reason?
    }

    let settings: SettingsStore
    /// Returns the Apple provider for a primary-model choice, or why it's unavailable.
    var appleFactory: (PrimaryModel) async -> Result<any AgentModelProvider, ProviderError>
    /// Returns Claude, or nil when it isn't configured (no API key).
    var claudeFactory: () -> (any AgentModelProvider)?
    /// Asks the user whether to continue with Claude (the "Ask first" policy).
    var askUser: (Reason, String) async -> EscalationAnswer = { _, _ in .cancel }

    enum EscalationAnswer { case once, always, cancel }

    init(settings: SettingsStore,
         appleFactory: ((PrimaryModel) async -> Result<any AgentModelProvider, ProviderError>)? = nil,
         claudeFactory: (() -> (any AgentModelProvider)?)? = nil) {
        self.settings = settings
        self.appleFactory = appleFactory ?? Self.defaultApple
        self.claudeFactory = claudeFactory ?? { [settings] in
            let config = settings.claudeConfig
            return config.apiKey.isEmpty ? nil : ClaudeProvider(config: config)
        }
    }

    static func defaultApple(_ choice: PrimaryModel) async -> Result<any AgentModelProvider, ProviderError> {
        switch choice {
        case .appleOnDevice:
            if case .unavailable(let r) = AppleProvider.availability(.onDevice) { return .failure(.unavailable(r)) }
            return .success(await AppleProvider.make(.onDevice))
        case .applePrivateCloud:
            if case .unavailable(let r) = AppleProvider.availability(.privateCloud) { return .failure(.unavailable(r)) }
            return .success(await AppleProvider.make(.privateCloud))
        case .appleAutomatic:
            if AppleProvider.availability(.privateCloud) == .available { return .success(await AppleProvider.make(.privateCloud)) }
            if case .unavailable(let r) = AppleProvider.availability(.onDevice) { return .failure(.unavailable(r)) }
            return .success(await AppleProvider.make(.onDevice))
        case .claude:
            return .failure(.unavailable("Claude is the primary model"))
        }
    }

    /// The provider a task starts on.
    func initialProvider(forceClaude: Reason? = nil) async -> Selection {
        if let reason = forceClaude {
            guard let claude = claudeFactory() else {
                return Selection(error: "\(reason.explanation) Add a Claude API key in Settings first.")
            }
            return Selection(provider: claude, escalation: reason)
        }
        if settings.primaryModel == .claude {
            guard let claude = claudeFactory() else {
                return Selection(error: "Claude is the primary model, but no API key is set. Add one in Settings.")
            }
            return Selection(provider: claude)
        }
        switch await appleFactory(settings.primaryModel) {
        case .success(let p):
            return Selection(provider: p)
        case .failure(let e):
            let reason = e.errorDescription ?? "unavailable"
            guard settings.escalationPolicy != .never, let claude = claudeFactory() else {
                return Selection(error: "\(reason) To use Oak without Apple Intelligence, add a Claude API key in Settings and allow escalation to Claude.")
            }
            var notice: String?
            if !settings.didShowAppleUnavailableNotice {
                settings.didShowAppleUnavailableNotice = true
                notice = "\(reason) Oak is using Claude instead."
            }
            return Selection(provider: claude, notice: notice, escalation: .primaryUnavailable(reason))
        }
    }

    /// Whether an error from `provider` should move the task to Claude.
    func escalationReason(for error: any Error, provider: any AgentModelProvider) -> Reason? {
        guard provider.id.isApple else { return nil }
        switch error {
        case ProviderError.contextOverflow: return .contextOverflow
        case ProviderError.guardrailViolation: return .guardrail
        case ProviderError.unavailable(let r): return .primaryUnavailable(r)
        case AgentAbort.noProgress(let r): return .noProgress(r)
        case AgentAbort.escalationRequested: return .userRequested
        default: return nil
        }
    }

    /// Applies the escalation policy.
    func decide(_ reason: Reason, endpointHost: String) async -> Decision {
        if reason.isExplicit { return claudeFactory() == nil ? .stop("Add a Claude API key in Settings to use Claude.") : .useClaude }
        guard claudeFactory() != nil else {
            return .stop("\(reason.explanation) Add a Claude API key in Settings to let Oak finish tasks like this with Claude.")
        }
        switch settings.escalationPolicy {
        case .never:
            return .stop("\(reason.explanation) Escalation to Claude is turned off, so this task can't be finished on-device.")
        case .automatic:
            return .useClaude
        case .askFirst:
            switch await askUser(reason, endpointHost) {
            case .once: return .useClaude
            case .always:
                settings.escalationPolicy = .automatic
                return .useClaude
            case .cancel: return .stop("\(reason.explanation) You chose not to continue with Claude.")
            }
        }
    }

    var claudeHost: String {
        URL(string: settings.claudeEndpoint)?.host() ?? "api.anthropic.com"
    }
}

/// Watches tool results for the no-progress signals (#9): the same tool error twice in a row, or
/// three consecutive page actions with no URL or DOM change.
nonisolated struct ProgressMonitor: Sendable {
    private var lastError: String?
    private var noEffectStreak = 0

    mutating func record(name: String, result: ToolResult) -> String? {
        if result.isError {
            let key = name + ":" + result.joinedText
            defer { lastError = key }
            if key == lastError { return "the same \(name) error twice in a row" }
        } else {
            lastError = nil
        }
        if result.noEffect {
            noEffectStreak += 1
            if noEffectStreak >= 3 { return "3 actions in a row had no visible effect" }
        } else if !result.isError, ["click", "type", "press_key", "select_option", "navigate", "scroll", "hover"].contains(name) {
            noEffectStreak = 0
        }
        return nil
    }
}
