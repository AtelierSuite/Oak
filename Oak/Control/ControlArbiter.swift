import Foundation
import Observation

/// The single source of truth for who controls the web view (#6).
@MainActor
@Observable
final class ControlArbiter {
    enum State: Equatable {
        case user
        case agent
        case handoff(reason: String)
    }

    private(set) var state: State = .user

    init() {}
}
