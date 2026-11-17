import Foundation
import Observation

/// Which model runs tasks first (#9).
nonisolated enum PrimaryModel: String, CaseIterable, Sendable, Identifiable {
    case appleAutomatic, appleOnDevice, applePrivateCloud, claude
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appleAutomatic: "Apple (automatic)"
        case .appleOnDevice: "Apple on-device"
        case .applePrivateCloud: "Apple Private Cloud"
        case .claude: "Claude"
        }
    }
}

/// When to hand a task to Claude (#9).
nonisolated enum EscalationPolicy: String, CaseIterable, Sendable, Identifiable {
    case askFirst, automatic, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .askFirst: "Ask first"
        case .automatic: "Automatic"
        case .never: "Never"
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

    // Model
    var primaryModel: PrimaryModel { didSet { defaults.set(primaryModel.rawValue, forKey: Keys.primaryModel) } }
    var escalationPolicy: EscalationPolicy { didSet { defaults.set(escalationPolicy.rawValue, forKey: Keys.escalation) } }
    /// The one-time notice when Apple Intelligence is unavailable and Claude is used instead.
    var didShowAppleUnavailableNotice: Bool { didSet { defaults.set(didShowAppleUnavailableNotice, forKey: Keys.appleNotice) } }

    // Claude (non-secret)
    var claudeEndpoint: String { didSet { defaults.set(claudeEndpoint, forKey: Keys.endpoint) } }
    var claudeModel: String { didSet { defaults.set(claudeModel, forKey: Keys.claudeModel) } }
    var claudeEffort: String { didSet { defaults.set(claudeEffort, forKey: Keys.effort) } }
    var claudeMaxTokens: Int { didSet { defaults.set(claudeMaxTokens, forKey: Keys.maxTokens) } }
    var claudeRefusalFallback: Bool { didSet { defaults.set(claudeRefusalFallback, forKey: Keys.fallback) } }
    /// Bumped when Keychain-backed values change, so views refresh.
    private(set) var secretsVersion = 0

    enum Keys {
        static let maxSteps = "agent.maxSteps"
        static let maxDuration = "agent.maxDurationMinutes"
        static let showThinking = "agent.showThinkingSummaries"
        static let requireConfirmation = "agent.requireConfirmation"
        static let primaryModel = "model.primary"
        static let escalation = "model.escalation"
        static let appleNotice = "model.appleUnavailableNoticeShown"
        static let endpoint = "claude.endpoint"
        static let claudeModel = "claude.model"
        static let effort = "claude.effort"
        static let maxTokens = "claude.maxTokens"
        static let fallback = "claude.refusalFallback"
    }

    init(defaults: UserDefaults = .standard, keychain: KeychainStore = KeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain
        maxSteps = defaults.object(forKey: Keys.maxSteps) as? Int ?? 40
        maxDurationMinutes = defaults.object(forKey: Keys.maxDuration) as? Int ?? 10
        showThinkingSummaries = defaults.object(forKey: Keys.showThinking) as? Bool ?? true
        requireConfirmation = defaults.object(forKey: Keys.requireConfirmation) as? Bool ?? true
        primaryModel = defaults.string(forKey: Keys.primaryModel).flatMap(PrimaryModel.init) ?? .appleAutomatic
        escalationPolicy = defaults.string(forKey: Keys.escalation).flatMap(EscalationPolicy.init) ?? .askFirst
        didShowAppleUnavailableNotice = defaults.bool(forKey: Keys.appleNotice)
        claudeEndpoint = defaults.string(forKey: Keys.endpoint) ?? ClaudeConfig.defaultEndpoint.absoluteString
        claudeModel = defaults.string(forKey: Keys.claudeModel) ?? ClaudeConfig.defaultModel
        claudeEffort = defaults.string(forKey: Keys.effort) ?? "medium"
        claudeMaxTokens = defaults.object(forKey: Keys.maxTokens) as? Int ?? 32_000
        claudeRefusalFallback = defaults.object(forKey: Keys.fallback) as? Bool ?? true
    }

    /// Validates the Claude endpoint: https, or http://localhost for development. Returns an error.
    static func validateEndpoint(_ s: String) -> String? {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              let host = url.host(), !host.isEmpty else { return "Enter a full URL, like https://api.anthropic.com" }
        if scheme == "https" { return nil }
        if scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(host) { return nil }
        return "Use https (http is only allowed for localhost)."
    }

    /// `sk-…abcd` for display once a key is saved.
    var maskedAPIKey: String? {
        guard let key = claudeAPIKey, key.count > 8 else { return claudeAPIKey == nil ? nil : "••••" }
        return String(key.prefix(3)) + "…" + String(key.suffix(4))
    }

    // MARK: Secrets (Keychain only)

    var claudeAPIKey: String? { _ = secretsVersion; return keychain.string(.claudeAPIKey) }
    var hasClaudeAPIKey: Bool { !(claudeAPIKey ?? "").isEmpty }

    func setClaudeAPIKey(_ key: String?) {
        keychain.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: .claudeAPIKey)
        secretsVersion += 1
    }

    var claudeCustomHeaders: [String: String] { _ = secretsVersion; return keychain.customHeaders }

    func setClaudeCustomHeaders(_ headers: [String: String]) {
        keychain.setCustomHeaders(headers)
        secretsVersion += 1
    }

    /// The Claude configuration for a task.
    var claudeConfig: ClaudeConfig {
        var c = ClaudeConfig()
        c.endpoint = URL(string: claudeEndpoint) ?? ClaudeConfig.defaultEndpoint
        c.apiKey = claudeAPIKey ?? ""
        c.model = claudeModel.trimmingCharacters(in: .whitespaces).isEmpty ? ClaudeConfig.defaultModel : claudeModel
        c.effort = claudeEffort
        c.maxTokens = claudeMaxTokens
        c.customHeaders = claudeCustomHeaders
        c.useRefusalFallback = claudeRefusalFallback
        return c
    }
}
