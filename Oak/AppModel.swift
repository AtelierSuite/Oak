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

    /// Text in the prompt bar (the arguments, when a command chip is selected).
    var promptText = "" {
        didSet { promptTextChanged() }
    }
    /// The slash command shown as a token chip in the prompt bar (#13), e.g. "order-groceries".
    var selectedCommand: String?
    /// An inline error under the prompt bar ("No skill named …").
    var promptError: String?
    /// The highlighted autocomplete row (keyboard navigation on Mac).
    var suggestionIndex = 0
    /// The sheet opened from the ⋯ menu (Skills or Settings).
    var presentedSheet: MenuSheet?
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
        session.registry.gates.append(Guardrails.clickGate(app: self))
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

    // MARK: Slash commands (#13)

    struct SlashSuggestion: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let description: String
        let hint: String?
        let isBuiltin: Bool
    }

    /// Autocomplete rows while the user types `/partial`.
    var slashSuggestions: [SlashSuggestion] {
        guard selectedCommand == nil, let partial = SlashCommandParser.partialCommand(promptText) else { return [] }
        let skillRows = skills.enabledSkills.map {
            SlashSuggestion(name: $0.name, description: $0.description, hint: $0.argumentsHint, isBuiltin: false)
        }
        let builtins = SlashCommand.Builtin.allCases.map {
            SlashSuggestion(name: $0.rawValue, description: $0.summary, hint: $0 == .claude ? "<prompt>" : nil, isBuiltin: true)
        }
        var scored: [(SlashSuggestion, Int)] = []
        for s in skillRows + builtins {
            if let score = SlashCommandParser.fuzzyScore(partial, in: s.name) { scored.append((s, score)) }
        }
        scored.sort { a, b in a.1 == b.1 ? a.0.name < b.0.name : a.1 < b.1 }
        return scored.map { $0.0 }
    }

    func chooseSuggestion(_ s: SlashSuggestion) {
        selectedCommand = s.name
        promptText = ""
        promptError = nil
        suggestionIndex = 0
        focusPrompt()
    }

    func clearCommand() {
        selectedCommand = nil
        promptError = nil
    }

    private func promptTextChanged() {
        promptError = nil
        suggestionIndex = 0
        // "/name " typed out in full becomes a chip.
        if selectedCommand == nil, promptText.hasPrefix("/"), let space = promptText.firstIndex(where: \.isWhitespace) {
            let name = String(promptText[promptText.index(after: promptText.startIndex)..<space])
            if skills.skill(named: name)?.enabled == true || SlashCommand.Builtin(rawValue: name) != nil {
                selectedCommand = name
                promptText = String(promptText[promptText.index(after: space)...])
            }
        }
    }

    /// Sends the prompt bar: a skill, a built-in, or a plain prompt.
    func submitPrompt() {
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let command: SlashCommand
        if let name = selectedCommand {
            command = SlashCommandParser.parse("/\(name) \(text)", skillNames: Set(skills.enabledSkills.map(\.name)))
        } else {
            command = SlashCommandParser.parse(text, skillNames: Set(skills.enabledSkills.map(\.name)))
        }
        switch command {
        case .plain(let p):
            guard !p.isEmpty, !session.isRunning else { return }
            session.start(prompt: p)
        case .skill(let name, let args):
            guard !session.isRunning else { return }
            runSkill(name, arguments: args)
        case .builtin(.claude, let args):
            guard !args.isEmpty, !session.isRunning else { promptError = "Type a prompt after /claude."; return }
            session.start(prompt: args, skill: nil, forceClaude: .userRequested)
        case .builtin(.stop, _):
            session.stop()
        case .unknown(let name):
            promptError = "No skill named \(name)."
            return
        }
        promptText = ""
        selectedCommand = nil
    }

    func focusPrompt(prefill: String? = nil) {
        if let prefill { promptText = prefill }
        promptFocusRequest += 1
    }
}
