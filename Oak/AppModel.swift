import Foundation
import Observation

/// App-wide state, injected through the SwiftUI environment.
@MainActor
@Observable
final class AppModel {
    let settings: SettingsStore
    let browser: BrowserEngine
    let arbiter: ControlArbiter
    let skills: SkillStore
    let session: AgentSession

    /// Text in the prompt bar.
    var promptText = ""
    /// Whether the prompt bar has keyboard focus.
    var promptIsFocused = false
    /// Incremented to ask the prompt bar to take focus (⌘L, "Run" on a skill).
    private(set) var promptFocusRequest = 0

    init(settings: SettingsStore = SettingsStore(),
         browser: BrowserEngine = BrowserEngine(),
         arbiter: ControlArbiter = ControlArbiter(),
         skills: SkillStore = SkillStore()) {
        self.settings = settings
        self.browser = browser
        self.arbiter = arbiter
        self.skills = skills
        self.session = AgentSession()
        session.app = self
        arbiter.attach(browser)
    }

    /// Picks the model provider for a task. Replaced by `ModelRouter` (#9); tests inject mocks.
    @ObservationIgnored var providerResolver: (@MainActor () async -> (any AgentModelProvider)?)?

    func resolveProvider() async -> (any AgentModelProvider)? {
        await providerResolver?()
    }

    /// The system prompt for the current task.
    var systemPrompt: String { SystemPrompt.text }

    func focusPrompt(prefill: String? = nil) {
        if let prefill { promptText = prefill }
        promptFocusRequest += 1
    }
}
