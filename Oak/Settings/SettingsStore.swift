import Foundation
import Observation

/// Non-secret settings, persisted in `UserDefaults` (#14). Secrets go in `KeychainStore`.
@MainActor
@Observable
final class SettingsStore {
    init() {}
}
