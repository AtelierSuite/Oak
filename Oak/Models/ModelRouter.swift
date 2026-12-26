import Foundation

/// Picks the one model a task runs on: Apple Private Cloud Compute, Claude or OpenAI (#9).
@MainActor
final class ModelRouter {
    struct Selection {
        var provider: (any AgentModelProvider)?
        var error: String?
    }

    let settings: SettingsStore
    /// Returns the Private Cloud Compute provider, or why it's unavailable.
    var appleFactory: () async -> Result<any AgentModelProvider, ProviderError>
    /// Returns Claude, or nil when it isn't configured (no API key).
    var claudeFactory: () -> (any AgentModelProvider)?

    init(settings: SettingsStore,
         appleFactory: (() async -> Result<any AgentModelProvider, ProviderError>)? = nil,
         claudeFactory: (() -> (any AgentModelProvider)?)? = nil) {
        self.settings = settings
        self.appleFactory = appleFactory ?? Self.defaultApple
        self.claudeFactory = claudeFactory ?? { [settings] in
            guard let config = settings.claudeConfig, !config.apiKey.isEmpty else { return nil }
            return ClaudeProvider(config: config)
        }
    }

    static func defaultApple() async -> Result<any AgentModelProvider, ProviderError> {
        if case .unavailable(let r) = AppleProvider.availability() { return .failure(.unavailable(r)) }
        return .success(await AppleProvider.make())
    }

    /// The provider for a task: the primary model, never a fallback.
    func provider() async -> Selection {
        switch settings.primaryModel {
        case .openAI:
            guard let provider = settings.openAIProvider else {
                return Selection(error: String(localized: "Add an OpenAI API key in Settings."))
            }
            return Selection(provider: provider)
        case .claude:
            if let error = SettingsStore.validateEndpoint(settings.claudeEndpoint) { return Selection(error: error) }
            guard let claude = claudeFactory() else {
                return Selection(error: String(localized: "Claude is the selected model, but no API key is set. Add one in Settings."))
            }
            return Selection(provider: claude)
        case .applePrivateCloud:
            switch await appleFactory() {
            case .success(let p): return Selection(provider: p)
            case .failure(let e):
                let reason = e.errorDescription ?? String(localized: "Private Cloud Compute is unavailable.")
                return Selection(error: String(localized: "\(reason) To use Claude or OpenAI instead, choose it as the model in Settings."))
            }
        }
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
