import Foundation
import Observation

/// The model every task runs on (#9).
nonisolated enum PrimaryModel: String, CaseIterable, Sendable, Identifiable {
    case applePrivateCloud, claude, openAI
    var id: String { rawValue }
    var title: String {
        switch self {
        case .applePrivateCloud: "Apple Private Cloud Compute"
        case .claude: "Claude"
        case .openAI: "OpenAI"
        }
    }
}

nonisolated enum TaskHistoryRetention: String, CaseIterable, Sendable, Codable, Identifiable {
    case off
    case sevenDays
    case thirtyDays
    case forever

    var id: String { rawValue }

    var days: Int? {
        switch self {
        case .off: 0
        case .sevenDays: 7
        case .thirtyDays: 30
        case .forever: nil
        }
    }

    var title: String {
        switch self {
        case .off: String(localized: "Don't save")
        case .sevenDays: String(localized: "7 days")
        case .thirtyDays: String(localized: "30 days")
        case .forever: String(localized: "Forever")
        }
    }
}

/// Non-secret settings, persisted in `UserDefaults` (#14). Secrets go in `KeychainStore`.
@MainActor
@Observable
final class SettingsStore {
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let keychain: KeychainStore

    // Agent
    var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: Keys.maxSteps) } }
    var maxDurationMinutes: Int { didSet { defaults.set(maxDurationMinutes, forKey: Keys.maxDuration) } }
    var showThinkingSummaries: Bool { didSet { defaults.set(showThinkingSummaries, forKey: Keys.showThinking) } }
    /// Require confirm_action for sensitive actions. Purchases and payments always require it (#15).
    var requireConfirmation: Bool { didSet { defaults.set(requireConfirmation, forKey: Keys.requireConfirmation) } }
    var historyRetention: TaskHistoryRetention { didSet { defaults.set(historyRetention.rawValue, forKey: Keys.historyRetention) } }

    // Model
    var primaryModel: PrimaryModel { didSet { defaults.set(primaryModel.rawValue, forKey: Keys.primaryModel) } }

    var openAIModel: String { didSet { defaults.set(openAIModel, forKey: Keys.openAIModel) } }

    var openAIAPIKey: String? { _ = secretsVersion; return keychain.string(.openAIAPIKey) }

    func setOpenAIAPIKey(_ key: String?) {
        keychain.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: .openAIAPIKey)
        secretsVersion += 1
    }

    var openAIProvider: OpenAIProvider? {
        guard let key = openAIAPIKey, !key.isEmpty else { return nil }
        return OpenAIProvider(key: key, model: openAIModel)
    }

    // Claude (non-secret)
    var claudeEndpoint: String { didSet { defaults.set(claudeEndpoint, forKey: Keys.endpoint) } }
    var claudeModel: String { didSet { defaults.set(claudeModel, forKey: Keys.claudeModel) } }
    /// Bumped when Keychain-backed values change, so views refresh.
    private(set) var secretsVersion = 0

    enum Keys {
        static let maxSteps = "agent.maxSteps"
        static let maxDuration = "agent.maxDurationMinutes"
        static let showThinking = "agent.showThinkingSummaries"
        static let requireConfirmation = "agent.requireConfirmation"
        static let historyRetention = "privacy.historyRetention"
        static let primaryModel = "model.primary"
        static let openAIModel = "openai.model"
        static let endpoint = "claude.endpoint"
        static let claudeModel = "claude.model"
    }

    init(defaults: UserDefaults = .standard, keychain: KeychainStore = KeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain
        maxSteps = defaults.object(forKey: Keys.maxSteps) as? Int ?? 40
        maxDurationMinutes = defaults.object(forKey: Keys.maxDuration) as? Int ?? 10
        showThinkingSummaries = defaults.object(forKey: Keys.showThinking) as? Bool ?? true
        requireConfirmation = defaults.object(forKey: Keys.requireConfirmation) as? Bool ?? true
        historyRetention = defaults.string(forKey: Keys.historyRetention).flatMap(TaskHistoryRetention.init) ?? .thirtyDays
        primaryModel = defaults.string(forKey: Keys.primaryModel).flatMap(PrimaryModel.init) ?? .applePrivateCloud
        openAIModel = defaults.string(forKey: Keys.openAIModel) ?? OpenAIProvider.defaultModel
        claudeEndpoint = defaults.string(forKey: Keys.endpoint) ?? ClaudeConfig.defaultEndpoint.absoluteString
        claudeModel = defaults.string(forKey: Keys.claudeModel) ?? ClaudeConfig.defaultModel
    }

    /// Validates the Claude endpoint: https, or http://localhost for development. Returns an error.
    static func validateEndpoint(_ s: String) -> String? {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              let host = url.host(), !host.isEmpty else { return String(localized: "Enter a full URL, like https://api.anthropic.com") }
        if scheme == "https" { return nil }
        if scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(host) { return nil }
        return String(localized: "Use https (http is only allowed for localhost).")
    }

    /// `sk-…abcd` for display once a key is saved.
    var maskedAPIKey: String? {
        Self.mask(claudeAPIKey)
    }

    static func mask(_ key: String?) -> String? {
        guard let key, key.count > 8 else { return key == nil ? nil : "••••" }
        return String(key.prefix(3)) + "…" + String(key.suffix(4))
    }

    // MARK: Secrets (Keychain only)

    var claudeAPIKey: String? { _ = secretsVersion; return keychain.string(.claudeAPIKey) }
    var hasClaudeAPIKey: Bool { !(claudeAPIKey ?? "").isEmpty }

    func setClaudeAPIKey(_ key: String?) {
        keychain.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: .claudeAPIKey)
        secretsVersion += 1
    }

    /// Nil when the endpoint is invalid: falling back to the default would send a gateway's key to Anthropic.
    var claudeConfig: ClaudeConfig? {
        guard Self.validateEndpoint(claudeEndpoint) == nil,
              let endpoint = URL(string: claudeEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var c = ClaudeConfig()
        c.endpoint = endpoint
        c.apiKey = claudeAPIKey ?? ""
        c.model = claudeModel.trimmingCharacters(in: .whitespaces).isEmpty ? ClaudeConfig.defaultModel : claudeModel
        return c
    }
}
