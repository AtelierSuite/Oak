import Foundation
import Observation

/// The provider-agnostic agent loop (#7).
@MainActor
@Observable
final class AgentSession {
    weak var app: AppModel?
    private(set) var isRunning = false

    init() {}

    func start(prompt: String) {
        // Implemented in #7.
    }

    func stop() {
        isRunning = false
    }
}
