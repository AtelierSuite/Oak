import Foundation
import Observation

/// Non-secret settings, persisted in `UserDefaults` (#14). Secrets go in `KeychainStore`.
@MainActor
@Observable
final class SettingsStore {
    @ObservationIgnored let defaults: UserDefaults

    // Agent
    var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: Keys.maxSteps) } }
    var maxDurationMinutes: Int { didSet { defaults.set(maxDurationMinutes, forKey: Keys.maxDuration) } }
    var showThinkingSummaries: Bool { didSet { defaults.set(showThinkingSummaries, forKey: Keys.showThinking) } }

    enum Keys {
        static let maxSteps = "agent.maxSteps"
        static let maxDuration = "agent.maxDurationMinutes"
        static let showThinking = "agent.showThinkingSummaries"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        maxSteps = defaults.object(forKey: Keys.maxSteps) as? Int ?? 40
        maxDurationMinutes = defaults.object(forKey: Keys.maxDuration) as? Int ?? 10
        showThinkingSummaries = defaults.object(forKey: Keys.showThinking) as? Bool ?? true
    }
}
