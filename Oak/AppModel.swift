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
    /// Secure secret entry and fill (#11).
    let secrets: SecretVault
    /// Hands the page to the user and takes it back (#10).
    let handoff: HandoffCoordinator
    /// Picks Apple or Claude per task and handles escalation (#9).
    var router: ModelRouter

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
        self.router = ModelRouter(settings: settings)
        self.handoff = HandoffCoordinator(browser: browser, arbiter: arbiter)
        self.secrets = SecretVault(browser: browser, redactor: session.redactor)
        session.app = self
        session.registry.gates.append(SecretTools.gate(app: self))
        handoff.onWaitingChanged = { [weak session] waiting in session?.setWaitingForUser(waiting) }
        router.askUser = { [weak session] reason, host in
            await session?.askToEscalate(reason, host: host) ?? .cancel
        }
        arbiter.attach(browser)
    }

    /// Overrides the router with a fixed provider (tests and fixtures).
    @ObservationIgnored var providerResolver: (@MainActor () async -> (any AgentModelProvider)?)?

    func resolveProvider() async -> (any AgentModelProvider)? {
        await providerResolver?()
    }

    /// The system prompt: the stable main prompt, then the skills index as a separate block
    /// (its own cache breakpoint for Claude, #8/#12).
    var systemPrompt: String {
        guard let index = skills.promptIndex else { return SystemPrompt.text }
        return SystemPrompt.text + ClaudeRequestBuilder.systemSectionBreak + index
    }

    /// Runs `/name args` (#12, #13).
    func runSkill(_ name: String, arguments: String) {
        guard let skill = skills.skill(named: name), skill.enabled else {
            session.finalAnswer = "⚠️ No enabled skill named \(name)."
            return
        }
        session.start(prompt: SkillStore.invocationMessage(skill, arguments: arguments), skill: skill,
                      forceClaude: skill.model == .claude ? .skillRequiresClaude : nil)
    }

    /// Imports a skill opened with Oak ("Open in Oak", share sheet, drag and drop).
    func importSkill(from url: URL) {
        do {
            let skill = try skills.importSkill(from: url, mode: .replace)
            session.finalAnswer = "Imported the skill **/\(skill.name)**."
        } catch {
            skills.lastImportError = error.localizedDescription
            session.finalAnswer = "⚠️ " + error.localizedDescription
        }
    }

    func focusPrompt(prefill: String? = nil) {
        if let prefill { promptText = prefill }
        promptFocusRequest += 1
    }
}
