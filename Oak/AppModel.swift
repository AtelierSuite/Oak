import Foundation
import Observation
import EnhancedNavigation

/// App-wide state, injected through the SwiftUI environment.
@MainActor
@Observable
final class AppModel {
    let settings: SettingsStore
    let browser: BrowserEngine
    let arbiter: ControlArbiter
    let skills: SkillStore
    let history: TaskHistoryStore
    let session: AgentSession
    /// Secure secret entry and fill (#11).
    let secrets: SecretVault
    /// Hands the page to the user and takes it back (#10).
    let handoff: HandoffCoordinator
    /// Picks the model tasks run on: Private Cloud Compute, Claude or OpenAI (#9).
    var router: ModelRouter

    /// Text in the prompt bar (the arguments, when a command chip is selected).
    var promptText: String {
        get { promptFieldText }
        set {
            promptFieldText = newValue
            recognizeTypedCommand()
        }
    }
    // Let the field commit its edit before replacing a typed command with a chip.
    var promptFieldText = "" {
        didSet {
            promptError = nil
            suggestionIndex = 0
        }
    }
    /// The slash command shown as a token chip in the prompt bar (#13), e.g. "order-groceries".
    var selectedCommand: String?
    /// An inline error under the prompt bar ("No skill named …").
    var promptError: String?
    /// The highlighted autocomplete row (keyboard navigation on Mac).
    var suggestionIndex = 0
    /// The open Skills, History or Settings sheet.
    var presentedSheet: MenuSheet?
    var pendingSkillDraft: SkillDraft?
    /// Whether the prompt bar has keyboard focus.
    var promptIsFocused = false {
        didSet { if oldValue, !promptIsFocused { omniboxEditing = false } }
    }
    /// When true, the next submitted prompt continues the previous conversation instead of starting fresh.
    var continuingNextPrompt = false
    /// Incremented to ask the prompt bar to take focus (⌘L, "Run" on a skill).
    private(set) var promptFocusRequest = 0

    /// The tab UI's tabs (EnhancedNavigation); each maps to one of `browser`'s web views.
    let tabStore = BrowserTabStore.restoredForOak()
    @ObservationIgnored private var tabSync: BrowserTabSync?

    /// Connects the tab UI to the browser, once, when the browser screen first appears.
    @discardableResult
    func attachTabs() -> BrowserTabSync {
        if let tabSync { return tabSync }
        let sync = BrowserTabSync(store: tabStore, browser: browser)
        tabSync = sync
        tabStore.loadPersistedSnapshots()
        return sync
    }

    /// iPad and Mac: the toolbar omnibox shows the prompt field instead of the page title.
    var omniboxEditing = false {
        didSet { if oldValue, !omniboxEditing { promptIsFocused = false } }
    }

    func endPromptEditing() {
        promptIsFocused = false
        omniboxEditing = false
    }

    /// Tabs stay put while the agent works: it acts on the selected tab.
    var canChangeTabs: Bool { !session.isRunning }

    func openNewTab() {
        guard canChangeTabs else { return }
        if tabStore.isShowingTabSwitcher { tabStore.hideTabSwitcher() }
        tabStore.openTab()
    }

    func closeSelectedTab() {
        guard canChangeTabs, tabStore.canCloseTabs else { return }
        tabStore.close(tabStore.selectedTabID)
    }

    func selectAdjacentTab(_ offset: Int) {
        guard canChangeTabs, !tabStore.isShowingTabSwitcher else { return }
        tabStore.selectAdjacentTab(offset: offset)
    }

    func toggleTabOverview() {
        if tabStore.isShowingTabSwitcher {
            tabStore.hideTabSwitcher()
        } else if canChangeTabs {
            endPromptEditing()
            tabStore.showTabSwitcher()
        }
    }

    init(settings: SettingsStore = SettingsStore(),
         browser: BrowserEngine = BrowserEngine(),
         arbiter: ControlArbiter = ControlArbiter(),
         skills: SkillStore = SkillStore(),
         history: TaskHistoryStore = TaskHistoryStore()) {
        self.settings = settings
        self.browser = browser
        self.arbiter = arbiter
        self.skills = skills
        self.history = history
        self.session = AgentSession()
        self.router = ModelRouter(settings: settings)
        self.handoff = HandoffCoordinator(browser: browser, arbiter: arbiter)
        self.secrets = SecretVault(browser: browser, redactor: session.redactor)
        session.app = self
        session.registry.gates.append(SecretTools.gate(app: self))
        session.registry.gates.append(Guardrails.actionGate(app: self))
        browser.resubmissionGate = { [weak self] url, operation in
            guard let self, self.arbiter.state == .agent else { return nil }
            guard !operation.isEmpty else { return Guardrails.resubmissionMessage }
            let action = Guardrails.Action("POST", input: .string(operation),
                                           finding: .address(url.absoluteString), browser: self.browser)
            return self.session.authorize(action) ? nil : Guardrails.resubmissionMessage
        }
        handoff.onWaitingChanged = { [weak session] waiting in session?.setWaitingForUser(waiting) }
        browser.onAskAboutSelection = { [weak self] in self?.askAboutSelection() }
        arbiter.attach(browser)
        history.prune(retention: settings.historyRetention)
    }

    /// Overrides the router with a fixed provider (tests and fixtures).
    @ObservationIgnored var providerResolver: (@MainActor () async -> (any AgentModelProvider)?)?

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
        session.start(prompt: SkillStore.invocationMessage(skill, arguments: arguments), skill: skill)
    }

    struct SkillConflict: Equatable {
        let url: URL
        let name: String
    }

    /// An import waiting for the user to confirm replacing the installed skill; the Skills sheet asks.
    var skillConflict: SkillConflict?

    /// Imports a skill opened with Oak ("Open in Oak", share sheet, drag and drop).
    func importSkill(from url: URL) {
        do {
            let skill = try skills.importSkill(from: url)
            session.finalAnswer = "Imported the skill **/\(skill.name)**."
        } catch SkillError.conflict(let name) where skillConflict == nil {
            skillConflict = SkillConflict(url: url, name: name)
            presentedSheet = .skills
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

    static let maxSuggestions = 6

    /// Autocomplete rows while the user types `/partial`.
    var slashSuggestions: [SlashSuggestion] {
        guard selectedCommand == nil, let partial = SlashCommandParser.partialCommand(promptText) else { return [] }
        let skillRows = skills.enabledSkills.map {
            SlashSuggestion(name: $0.name, description: $0.description, hint: $0.argumentsHint, isBuiltin: false)
        }
        let builtins = SlashCommand.Builtin.allCases.map {
            SlashSuggestion(name: $0.rawValue, description: $0.summary, hint: nil, isBuiltin: true)
        }
        var scored: [(SlashSuggestion, Int)] = []
        for s in skillRows + builtins {
            if let score = SlashCommandParser.fuzzyScore(partial, in: s.name) { scored.append((s, score)) }
        }
        scored.sort { a, b in a.1 == b.1 ? a.0.name < b.0.name : a.1 < b.1 }
        return scored.prefix(Self.maxSuggestions).map { $0.0 }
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

    func recognizeTypedCommand() {
        if selectedCommand == nil, promptText.hasPrefix("/"), let space = promptText.firstIndex(where: \.isWhitespace) {
            let name = String(promptText[promptText.index(after: promptText.startIndex)..<space])
            if skills.skill(named: name)?.enabled == true || SlashCommand.Builtin(rawValue: name) != nil {
                selectedCommand = name
                promptFieldText = String(promptText[promptText.index(after: space)...])
            }
        }
    }

    /// A prompt sent while the agent works, run as a follow-up once the task finishes.
    struct QueuedPrompt: Identifiable, Equatable {
        let id = UUID()
        /// What the user typed, as it would appear in the prompt bar ("/name args" for a command).
        let text: String
        let command: SlashCommand
    }

    /// Prompts waiting for the running task to finish, oldest first.
    var queuedPrompts: [QueuedPrompt] = []

    /// Recognizes input that is clearly a direct URL (e.g. `https://example.com`, `example.com/path`,
    /// `localhost:3000`) so the prompt bar can navigate instantly without invoking the agent.
    nonisolated static func directURL(for input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed), let host = url.host(), !host.isEmpty else { return nil }
            return url
        }
        if lower.hasPrefix("localhost:") || lower == "localhost" || lower.hasPrefix("localhost/") {
            return URL(string: "http://" + trimmed)
        }
        guard let url = URL(string: "https://" + trimmed),
              let host = url.host(), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }),
              let tld = labels.last, tld.count >= 2, tld.count <= 24,
              tld.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return url
    }

    /// Sends the prompt bar: a direct URL, a skill, a built-in, or a plain prompt.
    ///
    /// While the agent works, a plain prompt steers it (the model reads it before its next
    /// turn), and `queue` (or a command, which can't steer) holds it until the task finishes.
    func submitPrompt(queue: Bool = false) {
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !session.isRunning, selectedCommand == nil, !continuingNextPrompt,
           let url = Self.directURL(for: text) {
            promptText = ""
            promptError = nil
            session.finalAnswer = nil
            promptIsFocused = false
            omniboxEditing = false
            Task { await openTypedAddress(url, typed: text) }
            return
        }
        let command: SlashCommand
        if let name = selectedCommand {
            command = SlashCommandParser.parse("/\(name) \(text)", skillNames: Set(skills.enabledSkills.map(\.name)))
        } else {
            command = SlashCommandParser.parse(text, skillNames: Set(skills.enabledSkills.map(\.name)))
        }
        switch command {
        case .plain(let p) where p.isEmpty:
            return
        case .unknown(let name):
            promptError = String(localized: "No skill named \(name).")
            return
        case .builtin(.stop, _):
            session.stop()
        case .plain(let p) where session.isRunning && !queue:
            session.steer(p)
        default:
            if session.isRunning {
                let shown = selectedCommand.map { "/\($0)" + (text.isEmpty ? "" : " " + text) } ?? text
                queuedPrompts.append(QueuedPrompt(text: shown, command: command))
            } else {
                let continuing = continuingNextPrompt
                continuingNextPrompt = false
                run(command, continuing: continuing)
            }
        }
        promptText = ""
        selectedCommand = nil
    }

    /// Loads a typed address; if it fails, says why and puts the address back for editing.
    private func openTypedAddress(_ url: URL, typed: String) async {
        let tab = browser.webView
        do {
            // Longer than WebKit's own 60 s request timeout, so that failure is reported too.
            try await browser.navigate(to: url.absoluteString, timeout: 90)
        } catch BrowserError.navigationFailed(let reason) {
            guard browser.webView === tab, !session.isRunning else { return }
            if promptText.isEmpty, selectedCommand == nil { promptText = typed }
            promptError = String(localized: "Couldn't open \(url.host() ?? typed): \(reason)")
        } catch {}
    }

    /// Prepares the prompt bar for a follow-up question in the current conversation.
    func beginFollowUp() {
        continuingNextPrompt = true
        selectedCommand = nil
        promptError = nil
        focusPrompt()
    }

    private func run(_ command: SlashCommand, continuing: Bool) {
        switch command {
        case .plain(let p): session.start(prompt: p, continuing: continuing)
        case .skill(let name, let args): runSkill(name, arguments: args)
        case .builtin(.stop, _), .unknown: break
        }
    }

    /// Removes a queued prompt before it runs.
    func removeQueuedPrompt(_ id: QueuedPrompt.ID) {
        queuedPrompts.removeAll { $0.id == id }
    }

    /// Called when a task ends. After a completed task, the next queued prompt (or a steering
    /// message the model never got to read) runs as a follow-up in the same conversation. After
    /// Stop or an error, they go back into the prompt bar instead, so nothing runs unasked.
    func agentDidEnd(completed: Bool, unsentMessages: [String]) {
        queuedPrompts = unsentMessages.map { QueuedPrompt(text: $0, command: .plain($0)) } + queuedPrompts
        guard !queuedPrompts.isEmpty else { return }
        if completed {
            run(queuedPrompts.removeFirst().command, continuing: true)
        } else {
            let pending = queuedPrompts.map(\.text)
            queuedPrompts = []
            promptText = ([promptText] + pending).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    func focusPrompt(prefill: String? = nil) {
        if let prefill { promptText = prefill }
        if TabbedBrowser.usesWideLayout { omniboxEditing = true }
        promptFocusRequest += 1
    }

    func askAboutSelection() {
        guard !session.isRunning else { return }
        Task {
            guard let text = await browser.observer.selectedText(maxChars: AgentSession.pageContextMaxSelectionChars),
                  !text.isEmpty else { return }
            session.start(prompt: String(localized: "Explain the selected text."), selectedText: text)
        }
    }

    func rerunTask(_ record: TaskRecord) {
        guard !session.isRunning else { return }
        presentedSheet = nil
        if tabStore.isShowingTabSwitcher { tabStore.hideTabSwitcher() }
        let command = SlashCommandParser.parse(record.prompt, skillNames: Set(skills.enabledSkills.map(\.name)))
        switch command {
        case .skill(let name, let args):
            runSkill(name, arguments: args)
        case .plain(let p) where !p.isEmpty:
            session.start(prompt: p)
        default:
            session.start(prompt: record.prompt)
        }
    }

    func saveAsSkill(_ record: TaskRecord) {
        pendingSkillDraft = SkillDraft.from(record: record, existingNames: Set(skills.skills.map(\.name)))
        presentedSheet = .skills
    }
}
