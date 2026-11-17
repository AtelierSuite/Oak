import Foundation
import Observation
import SwiftUI

/// The single source of truth for who controls the web view (#6).
///
/// ```
/// .user ──start task──▶ .agent ──request_user_action / request_secret──▶ .handoff
///   ▲                    │  ▲                                              │
///   └──task ends/Stop────┘  └──────── condition met / Done / timeout ──────┘
/// ```
/// - `.user`: idle; the user browses freely.
/// - `.agent`: user input to the web view is blocked; agent tools are allowed.
/// - `.handoff`: user input is allowed; page-acting agent tools are rejected.
@MainActor
@Observable
final class ControlArbiter {
    enum State: Equatable {
        case user
        case agent
        case handoff(reason: String)

        var isHandoff: Bool { if case .handoff = self { true } else { false } }
    }

    private(set) var state: State = .user {
        didSet { if oldValue != state { apply(from: oldValue) } }
    }

    /// Called when the user taps Done during a handoff (#10).
    @ObservationIgnored var onHandoffDone: (() -> Void)?

    @ObservationIgnored private weak var browser: BrowserEngine?

    init(browser: BrowserEngine? = nil) {
        self.browser = browser
    }

    func attach(_ browser: BrowserEngine) {
        self.browser = browser
        apply(from: state)
    }

    // MARK: Transitions

    /// A task starts: the agent takes control.
    func beginTask() {
        state = .agent
    }

    /// The agent hands control to the user (#10, #11).
    func beginHandoff(reason: String) {
        guard state != .user else { return }
        state = .handoff(reason: reason)
    }

    /// The handoff ended (condition met, Done, or timeout): the agent takes control back.
    func endHandoff() {
        guard state.isHandoff else { return }
        state = .agent
    }

    /// The user tapped Done in the handoff banner.
    func userTappedDone() {
        onHandoffDone?()
    }

    /// The task ended (finished, failed or stopped): the user has control.
    func endTask() {
        state = .user
    }

    // MARK: Tool gating

    /// Why a tool may not run right now, or nil if it may.
    func rejection(for spec: ToolSpec) -> String? {
        guard spec.requiresPageLock else { return nil }
        switch state {
        case .agent: return nil
        case .handoff: return "Rejected: the user has control of the page right now (handoff in progress)."
        case .user: return "Rejected: the agent does not have control of the page."
        }
    }

    // MARK: Side effects

    private func apply(from old: State) {
        let locked = state == .agent
        browser?.webView.isUserInputLocked = locked
        browser?.agentHandlesDialogs = locked
        announce()
    }

    private func announce() {
        let message: String = switch state {
        case .user: "You have control of the page."
        case .agent: "Oak is browsing. The page is locked."
        case .handoff(let reason): "Your turn: \(reason)"
        }
        AccessibilityNotification.Announcement(message).post()
    }
}
