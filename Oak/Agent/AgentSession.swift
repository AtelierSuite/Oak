import Foundation
import Observation

/// The provider-agnostic agent loop (#7).
///
/// ```
/// start(prompt) → ControlArbiter → .agent
/// loop: provider.respond(conversation, tools, system) → stream text/progress
///       → run tool calls (read-only ones concurrently, page-acting ones in order)
///       → all results → Redactor → ONE user turn
///       stop on end_turn | Stop | budget (then one summary turn without tools) | error
/// end → ControlArbiter → .user; final answer card
/// ```
@MainActor
@Observable
final class AgentSession {
    enum Phase: Equatable {
        case idle
        case working
        case waitingForUser
        case error(String)
    }

    struct UserQuestion: Identifiable, Equatable {
        let id = UUID()
        let question: String
        let choices: [String]
    }

    struct ActionConfirmation: Identifiable, Equatable {
        let id = UUID()
        let summary: String
        let host: String
    }

    /// The outcome of one model turn.
    struct Turn {
        var message: AgentMessage
        var stopReason: StopReason
    }

    weak var app: AppModel?

    private(set) var phase: Phase = .idle
    /// The latest one-line progress update ("Opening search results…").
    private(set) var statusText: String = ""
    /// The final answer of the last task, shown in a card above the bottom bar.
    var finalAnswer: String?
    private(set) var lastRecord: TaskRecord?
    let transcript = Transcript()
    private(set) var activeProvider: ProviderID?
    private(set) var activeCapabilities: ProviderCapabilities?
    private(set) var usage = TokenUsage()
    private(set) var stepCount = 0
    private(set) var toolErrorCount = 0
    private(set) var noEffectActionCount = 0
    private(set) var escalationCount = 0
    private(set) var plan: [PlanItem] = []
    private(set) var notes: [String] = []
    @ObservationIgnored private var taskMemory = TaskMemory()
    @ObservationIgnored private var taskStartedAt: Date?

    /// The question or confirmation the UI should show (ask_user / confirm_action).
    private(set) var pendingQuestion: UserQuestion?
    private(set) var pendingConfirmation: ActionConfirmation?
    /// A Markdown result page staged by `present_result_page`, displayed in the WebView once done.
    private(set) var stagedResultPage: ResultPage?
    /// The step at which the user last approved a confirm_action (#15 action gate).
    private(set) var lastApprovedConfirmationStep: Int?
    /// The step at which an approval was used, so the page's own "Are you sure?" isn't asked again.
    private var approvalUsedStep: Int?

    /// The conversation of the current/last task (provider-neutral).
    private(set) var conversation = AgentConversation()

    // Configuration
    @ObservationIgnored var maxSteps = 40
    @ObservationIgnored var maxDuration: Duration = .seconds(600)
    @ObservationIgnored let registry: ToolRegistry
    @ObservationIgnored let redactor = Redactor()
    @ObservationIgnored var hygiene = ContextHygiene()

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var questionContinuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var confirmationContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var toolNames: [String: String] = [:]
    @ObservationIgnored private var progress = ProgressMonitor()
    @ObservationIgnored private var progressStall: String?
    @ObservationIgnored private var verification = VerificationTracker()
    /// The provider the current conversation belongs to; a follow-up on another model starts fresh.
    @ObservationIgnored private var conversationProvider: ProviderID?
    @ObservationIgnored private var warnedBudget = false
    @ObservationIgnored private var isContinuingTask = false
    @ObservationIgnored private var currentTaskPrompt: String?
    @ObservationIgnored private var userDisplayPrompt: String?
    /// `currentTaskPrompt` as the user typed it ("/name args" for a skill).
    @ObservationIgnored private var currentDisplayPrompt: String?
    @ObservationIgnored private var pendingSelectedText: String?
    /// Set when the user steers an internal-loop provider, so it stops at the next tool call
    /// and the message can be added to the conversation.
    @ObservationIgnored private var steerRequested = false

    /// Messages the user sent while the task runs, not yet seen by the model. They're added
    /// to the conversation before the next model turn.
    private(set) var pendingSteering: [String] = []

    /// Observed running flag (`task` itself is `@ObservationIgnored`, so views observe this).
    private(set) var isRunning = false {
        didSet { if isRunning != oldValue { ScreenAwake.set(isRunning) } }
    }

    init(registry: ToolRegistry? = nil) {
        self.registry = registry ?? ToolRegistry(BrowserTools.all() + InteractionTools.all() + TaskMemoryTools.all() + [HandoffTools.requestUserAction, SecretTools.requestSecret, SkillTools.loadSkill])
    }

    // MARK: Lifecycle

    /// The skill the current task runs (`/name`); its `allowed-domains` scope navigation (#15).
    private(set) var activeSkill: Skill?

    /// Starts a task on the selected model. `continuing` keeps the last task's conversation and
    /// transcript, for a follow-up prompt.
    func start(prompt: String, skill: Skill? = nil, continuing: Bool = false, selectedText: String? = nil) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning else { return }
        activeSkill = skill
        warnedBudget = false
        verification = VerificationTracker()
        let continuing = continuing && skill == nil && !conversation.messages.isEmpty
        isContinuingTask = continuing
        currentTaskPrompt = prompt
        pendingSelectedText = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        stagedResultPage = nil
        if !continuing {
            transcript.clear()
            lastRecord = nil
        }
        pendingSteering = []
        steerRequested = false
        let displayPrompt = skill.map { "/\($0.name)" + (prompt.contains("Arguments: ") ? " " + (prompt.components(separatedBy: "Arguments: ").last ?? "") : "") } ?? prompt
        currentDisplayPrompt = displayPrompt
        if !continuing || userDisplayPrompt == nil { userDisplayPrompt = displayPrompt }
        transcript.append(.userPrompt(displayPrompt))
        finalAnswer = nil
        usage = TokenUsage()
        stepCount = 0
        toolErrorCount = 0
        noEffectActionCount = 0
        escalationCount = 0
        lastApprovedConfirmationStep = nil
        approvalUsedStep = nil
        if !continuing {
            toolNames = [:]
            conversation = AgentConversation()
            taskMemory.clear()
            plan = []
            notes = []
            taskStartedAt = .now
        } else if taskStartedAt == nil {
            taskStartedAt = .now
        }
        conversation.appendUser(prompt)
        phase = .working
        statusText = String(localized: "Thinking…")
        if let app {
            maxSteps = app.settings.maxSteps
            maxDuration = .seconds(app.settings.maxDurationMinutes * 60)
            app.browser.resetVisitedHosts()
            app.secrets.taskHost = app.browser.url?.host()
            if let skill, !skill.allowedDomains.isEmpty {
                app.browser.navigationGate = Guardrails.domainGate(allowed: skill.allowedDomains, skill: skill.name)
                transcript.append(.notice(String(localized: "/\(skill.name) is limited to \(skill.allowedDomains.joined(separator: ", ")).")))
            } else {
                app.browser.navigationGate = nil
            }
            app.arbiter.beginTask()
        }
        isRunning = true
        task = Task { [weak self] in
            await self?.run()
        }
    }

    /// Stops the task from any state and returns control to the user.
    func stop() {
        guard isRunning else { return }
        task?.cancel()
        transcript.append(.notice(String(localized: "Stopped by the user.")))
        phase = .idle
        statusText = String(localized: "Stopped")
        end(completed: false)
    }

    /// Sends the user's message to the running task: the model sees it before its next turn,
    /// and if it was about to finish, it carries on with the message instead. Returns false
    /// when no task is running.
    @discardableResult
    func steer(_ message: String) -> Bool {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, !message.isEmpty else { return false }
        pendingSteering.append(message)
        // A provider running its own tool loop (Apple) only comes back to us at its next tool
        // call; this makes that call end the loop so the message can go in.
        steerRequested = true
        return true
    }

    /// Adds any pending steering messages to the conversation. Returns whether there were any.
    @discardableResult
    private func applySteering() -> Bool {
        guard !pendingSteering.isEmpty else { return false }
        for message in pendingSteering {
            transcript.append(.userPrompt(message))
            conversation.append(AgentMessage(role: .user, content: [.text(
                "The user sent a message while you were working on the task: \(message)")]))
        }
        pendingSteering = []
        steerRequested = false
        statusText = String(localized: "Reading your message…")
        return true
    }

    /// The transcript records every host visited during the task (#15).
    private func recordVisitedHosts() {
        guard let hosts = app?.browser.visitedHosts, !hosts.isEmpty else { return }
        var unique: [String] = []
        for h in hosts where !unique.contains(h) { unique.append(h) }
        transcript.append(.notice(String(localized: "Visited: \(unique.joined(separator: ", "))")))
    }

    /// Waits for the running task to finish (tests).
    func waitUntilFinished() async {
        while let t = task {
            await t.value
            if task == t { break }
        }
    }

    // MARK: Loop

    private func run() async {
        guard let app else { return finish(error: "The app is not ready.") }
        let provider: any AgentModelProvider
        if let resolver = app.providerResolver {
            guard let p = await resolver() else {
                return finish(error: "No model is available. Choose Private Cloud Compute, Claude or OpenAI in Settings.")
            }
            provider = p
        } else {
            let selection = await app.router.provider()
            guard let p = selection.provider else {
                return finish(error: selection.error ?? "No model is available.")
            }
            provider = p
        }
        if isContinuingTask, conversationProvider != provider.id {
            isContinuingTask = false
            conversation = AgentConversation()
            toolNames = [:]
            conversation.appendUser(currentTaskPrompt ?? "")
        }
        conversationProvider = provider.id
        activate(provider)
        if !isContinuingTask, let url = app.browser.url, url != BrowserEngine.welcomeURL {
            let selection: String?
            if let explicit = pendingSelectedText, !explicit.isEmpty {
                selection = explicit
            } else {
                selection = await app.browser.observer.selectedText(maxChars: Self.pageContextMaxSelectionChars)
            }
            pendingSelectedText = nil
            let contextBlock = Self.pageContextBlock(
                url: url.absoluteString,
                title: app.browser.title,
                selectedText: selection,
                redactor: redactor
            )
            if let firstIndex = conversation.messages.firstIndex(where: { $0.role == .user }),
               case .text(let original)? = conversation.messages[firstIndex].content.first {
                conversation.messages[firstIndex].content[0] = .text(contextBlock + "\n\n" + original)
            }
            let mode: PageSnapshot.Mode = provider.capabilities.prefersCompactSnapshots ? .compact : .full
            if let snap = try? await app.browser.observer.snapshot(mode: mode, textOnly: true) {
                conversation.append(AgentMessage(role: .user, content: [
                    .text(Self.initialPagePrefix + pageContent(snap.text, source: snap.url)),
                ]))
            }
        } else {
            pendingSelectedText = nil
        }
        let started = ContinuousClock.now

        while !Task.isCancelled {
            if stepCount >= maxSteps || ContinuousClock.now - started > maxDuration {
                await summarizeAfterBudget(provider)
                return
            }
            applySteering()
            if !provider.capabilities.managesContextServerSide {
                hygiene.apply(to: &conversation, toolNames: toolNames)
            }
            // App-level instructions go in system messages, never user turns, so page content
            // can't impersonate them (#15).
            if maxSteps - stepCount == 3, conversation.messages.last?.role == .user, !warnedBudget {
                warnedBudget = true
                conversation.append(AgentMessage(role: .system, content: [.text(
                    "Budget nearly exhausted: 3 steps left. Finish the task or wrap up with what you have.")]))
            }

            let turn: Turn
            do {
                if let looping = provider as? any ToolExecutingProvider {
                    turn = try await runInternalLoop(looping, started: started)
                } else {
                    stepCount += 1
                    turn = try await runTurn(provider, tools: registry.specs(for: provider.capabilities))
                }
            } catch is CancellationError {
                return
            } catch AgentAbort.steered {
                continue
            } catch AgentAbort.budgetExhausted {
                await summarizeAfterBudget(provider)
                return
            } catch AgentAbort.noProgress(let reason) {
                return finish(error: Self.noProgressMessage(reason))
            } catch {
                if Task.isCancelled { return }
                return finish(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            if Task.isCancelled { return }
            conversation.append(turn.message)

            let calls = turn.message.toolCalls
            if !calls.isEmpty {
                let results = await runTools(calls)
                if Task.isCancelled { return }
                conversation.append(AgentMessage(role: .user, content: results.map(ContentBlock.toolResult)))
                if let reason = progressStall, provider.id.isApple {
                    progressStall = nil
                    return finish(error: Self.noProgressMessage(reason))
                }
                continue
            }
            let text = turn.message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pendingSteering.isEmpty, turn.stopReason != .refusal {
                // The user said something while the model was answering: let it respond.
                if !text.isEmpty { transcript.append(.thought(redactor.redact(text)), provider: provider.id) }
                continue
            }
            switch turn.stopReason {
            case .pauseTurn:
                continue
            case .maxTokens:
                await presentStagedResultPageIfNeeded()
                return finish(answer: text + "\n\n_" + String(localized: "The model hit its output limit. Ask again to continue.") + "_")
            case .refusal:
                return finish(error: String(localized: "The model declined to continue this task."))
            default:
                if verification.shouldNudge() {
                    // A mid-conversation system message must follow a user turn.
                    conversation.append(AgentMessage(role: .user, content: [.text("(Oak app check before finishing.)")]))
                    conversation.append(AgentMessage(role: .system, content: [.text(VerificationTracker.nudge)]))
                    statusText = String(localized: "Checking the result…")
                    continue
                }
                await presentStagedResultPageIfNeeded()
                return finish(answer: text.isEmpty ? String(localized: "Done.") : text)
            }
        }
    }

    private func activate(_ provider: any AgentModelProvider) {
        activeProvider = provider.id
        activeCapabilities = provider.capabilities
        progress = ProgressMonitor()
        progressStall = nil
    }

    /// Foundation Models runs the tool loop itself; each `Tool.call` comes back through this
    /// executor, which runs the tool exactly like the regular path and records it (#9).
    private func runInternalLoop(_ provider: any ToolExecutingProvider, started: ContinuousClock.Instant) async throws -> Turn {
        stepCount += 1
        let tools = registry.specs(for: provider.capabilities)
        let executor: ToolExecutor = { [weak self] call in
            guard let self else { throw CancellationError() }
            return try await self.executeInline(call, started: started)
        }
        var blocks: [ContentBlock] = []
        var stop: StopReason = .endTurn
        let system = app?.systemPrompt ?? SystemPrompt.text
        for try await event in provider.respond(to: requestConversation(), tools: tools, system: system, executor: executor) {
            try Task.checkCancellation()
            switch event {
            case .textDelta(let d):
                if case .text(let t)? = blocks.last { blocks[blocks.count - 1] = .text(t + d) } else { blocks.append(.text(d)) }
                if case .text(let t)? = blocks.last { updateStatus(fromText: t) }
            case .usage(let u): usage = usage + u
            case .turnEnded(let r): stop = r
            case .notice(let n): transcript.append(.notice(n), provider: provider.id)
            default: break
            }
        }
        // Keep only the final text: tool calls and results were already appended as they ran.
        return Turn(message: AgentMessage(role: .assistant, content: blocks), stopReason: stop)
    }

    private func executeInline(_ call: ToolCall, started: ContinuousClock.Instant) async throws -> ToolResult {
        try Task.checkCancellation()
        if steerRequested { steerRequested = false; throw AgentAbort.steered }
        if stepCount >= maxSteps || ContinuousClock.now - started > maxDuration { throw AgentAbort.budgetExhausted }
        stepCount += 1
        conversation.append(AgentMessage(role: .assistant, content: [.toolCall(call)]))
        let result = await runOne(call)
        conversation.append(AgentMessage(role: .user, content: [.toolResult(result)]))
        if let stall = progressStall {
            progressStall = nil
            throw AgentAbort.noProgress(stall)
        }
        return result
    }

    static func noProgressMessage(_ reason: String) -> String {
        String(localized: "Stopped because the model wasn't making progress (\(reason)).")
    }

    /// Streams one model turn into an assistant message, keeping block order.
    private func runTurn(_ provider: any AgentModelProvider, tools: [ToolSpec]) async throws -> Turn {
        var blocks: [ContentBlock] = []
        var stop: StopReason = .endTurn
        var thinking = ""
        let system = app?.systemPrompt ?? SystemPrompt.text
        for try await event in provider.respond(to: requestConversation(), tools: tools, system: system) {
            try Task.checkCancellation()
            switch event {
            case .textDelta(let d):
                if case .text(let t)? = blocks.last { blocks[blocks.count - 1] = .text(t + d) } else { blocks.append(.text(d)) }
                if case .text(let t)? = blocks.last { updateStatus(fromText: t) }
            case .thinkingSummary(let s):
                thinking += s
                if app?.settings.showThinkingSummaries ?? true { updateStatus(fromText: thinking) }
            case .toolCall(let call):
                blocks.append(.toolCall(call))
            case .opaque(let block):
                blocks.append(.opaque(block))
            case .usage(let u):
                usage = usage + u
            case .turnEnded(let reason):
                stop = reason
            case .notice(let n):
                transcript.append(.notice(n), provider: provider.id)
            }
        }
        let trimmedThinking = thinking.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedThinking.isEmpty {
            transcript.append(.thought(redactor.redact(trimmedThinking)), provider: provider.id)
        }
        let text = blocks.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, blocks.contains(where: { if case .toolCall = $0 { true } else { false } }) {
            transcript.append(.thought(redactor.redact(text)), provider: provider.id)
        }
        return Turn(message: AgentMessage(role: .assistant, content: blocks), stopReason: stop)
    }

    /// Runs a turn's tool calls: consecutive read-only calls concurrently, page-acting calls in
    /// order. Returns all results, redacted, in call order.
    private func runTools(_ calls: [ToolCall]) async -> [ToolResult] {
        var results: [ToolResult] = []
        var index = 0
        while index < calls.count {
            var batch = [calls[index]]
            if registry.tool(named: calls[index].name)?.runsConcurrently == true {
                while index + batch.count < calls.count,
                      registry.tool(named: calls[index + batch.count].name)?.runsConcurrently == true {
                    batch.append(calls[index + batch.count])
                }
            }
            index += batch.count
            if batch.count == 1 {
                results.append(await runOne(batch[0]))
            } else {
                let rows = batch.map { beginStep($0) }
                // Read-only tools interleave on the main actor while they await the page.
                let registry = self.registry
                let app = self.app
                let tasks = batch.map { call in Task { @MainActor in await registry.run(call, app: app) } }
                var out: [ToolResult] = []
                await withTaskCancellationHandler {
                    for t in tasks { out.append(await t.value) }
                } onCancel: {
                    for t in tasks { t.cancel() }
                }
                for (i, r) in out.enumerated() {
                    let redacted = redactor.redact(r)
                    endStep(rows[i], redacted)
                    results.append(redacted)
                }
            }
            if Task.isCancelled { break }
        }
        return results
    }

    private func runOne(_ call: ToolCall) async -> ToolResult {
        let row = beginStep(call)
        let result = redactor.redact(await registry.run(call, app: app))
        endStep(row, result)
        if let stall = progress.record(name: call.name, result: result) { progressStall = stall }
        verification.record(name: call.name, input: call.input, result: result)
        return result
    }

    private func beginStep(_ call: ToolCall) -> Int {
        toolNames[call.id] = call.name
        statusText = Self.progressText(for: call)
        let input = JSBridge.truncate(redactor.redact(call.input).jsonString, limit: 240)
        transcript.append(.toolCall(name: call.name, input: input == "{}" ? "" : input, result: "…", isError: false),
                          provider: activeProvider)
        return transcript.steps.count - 1
    }

    private func endStep(_ row: Int, _ result: ToolResult) {
        if result.isError { toolErrorCount += 1 }
        if result.noEffect { noEffectActionCount += 1 }
        let hasImage = result.content.contains { if case .image = $0 { true } else { false } }
        let text = (hasImage ? "[image] " : "") + result.joinedText
        let summary = JSBridge.truncate(Self.stripPageWrapper(text).replacingOccurrences(of: "\n", with: " · "), limit: 200)
        transcript.completeToolCall(index: row, result: summary, isError: result.isError)
    }

    func updatePlan(_ items: [PlanItem]) {
        taskMemory.updatePlan(items) { Redactor.redactTokens(redactor.redact($0)).0 }
        plan = taskMemory.plan
        if let active = plan.first(where: { $0.status == .inProgress }) {
            statusText = JSBridge.truncate(active.text, limit: 90)
        }
    }

    @discardableResult
    func appendNote(_ text: String) -> Bool {
        let added = taskMemory.appendNote(text) { Redactor.redactTokens(redactor.redact($0)).0 }
        notes = taskMemory.notes
        return added
    }

    func requestConversation() -> AgentConversation {
        var prepared = redactor.redact(conversation)
        if let block = taskMemory.renderedBlock() {
            let safe = Redactor.redactTokens(redactor.redact(block)).0
            prepared.append(AgentMessage(role: .system, content: [.text(safe)]))
        }
        return prepared
    }

    /// One extra turn with tools disabled, asking for a summary of progress (#7 budgets).
    private func summarizeAfterBudget(_ provider: any AgentModelProvider) async {
        transcript.append(.notice(String(localized: "Step or time budget reached; asking for a summary.")))
        conversation.append(AgentMessage(role: .system, content: [.text(
            "The step or time budget for this task is exhausted. Do not call any tools. Summarize what you did, what you found, and what is left for the user to do.")]))
        do {
            var parts: [String] = []
            for try await event in provider.respond(to: requestConversation(), tools: [], system: app?.systemPrompt ?? SystemPrompt.text) {
                if case .textDelta(let d) = event { parts.append(d) }
            }
            let text = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            await presentStagedResultPageIfNeeded()
            finish(answer: text.isEmpty ? String(localized: "I ran out of steps before finishing.") : text)
        } catch {
            await presentStagedResultPageIfNeeded()
            finish(answer: String(localized: "I ran out of steps before finishing, and couldn't summarize: \(error.localizedDescription)"))
        }
    }

    /// Stages a Markdown result page to be presented in the WebView once the task finishes.
    func stageResultPage(title: String, markdown: String) {
        stagedResultPage = ResultPage(
            title: redactor.redact(title),
            markdown: redactor.redact(markdown),
            prompt: currentDisplayPrompt.map { redactor.redact($0) }
        )
    }

    /// Loads any staged result page into the browser right before finishing the task.
    private func presentStagedResultPageIfNeeded() async {
        guard !Task.isCancelled, let page = stagedResultPage else { return }
        stagedResultPage = nil
        statusText = String(localized: "Presenting result page…")
        await app?.browser.loadResultPage(page)
    }

    // `stop()` already ended a cancelled task, and another may be running by now.
    private func finish(answer: String) {
        guard !Task.isCancelled else { return }
        let answer = redactor.redact(answer)
        transcript.append(.answer(answer), provider: activeProvider)
        finalAnswer = answer
        phase = .idle
        statusText = String(localized: "Done")
        end(completed: true)
    }

    private func finish(error message: String) {
        guard !Task.isCancelled else { return }
        let message = redactor.redact(message)
        transcript.append(.error(message), provider: activeProvider)
        finalAnswer = "⚠️ " + message
        phase = .error(message)
        statusText = message
        end(completed: false)
    }

    /// Returns control to the user, then lets the app run the next queued prompt.
    private func end(completed: Bool) {
        task = nil
        isRunning = false
        steerRequested = false
        stagedResultPage = nil
        let unsent = pendingSteering
        pendingSteering = []
        recordVisitedHosts()
        // Save before secrets.endTask() clears the Redactor so no secret can reach disk.
        recordTaskHistory(completed: completed)
        app?.browser.navigationGate = nil
        answerPendingPrompts()
        app?.secrets.endTask()
        app?.arbiter.endTask()
        app?.agentDidEnd(completed: completed, unsentMessages: unsent)
    }

    private func recordTaskHistory(completed: Bool) {
        guard let app, let rawPrompt = userDisplayPrompt ?? currentTaskPrompt, !rawPrompt.isEmpty else { return }
        func clean(_ s: String) -> String { Redactor.redactTokens(redactor.redact(s)).0 }
        var hosts: [String] = []
        for h in app.browser.visitedHosts where !h.isEmpty && !hosts.contains(h) {
            hosts.append(h)
        }
        let modelLabel: String?
        switch activeProvider {
        case .claude: modelLabel = app.settings.claudeModel
        case .openAI: modelLabel = app.settings.openAIModel
        case .apple: modelLabel = ProviderID.apple.description
        case .mock(let name): modelLabel = name
        case nil: modelLabel = nil
        }
        let record = TaskRecord(
            prompt: clean(rawPrompt),
            startedAt: taskStartedAt ?? .now,
            finishedAt: .now,
            succeeded: completed,
            finalAnswer: finalAnswer.map(clean),
            steps: TaskHistoryStore.sanitizedSteps(transcript.steps, redactor: redactor),
            plan: plan.map { PlanItem(id: $0.id, text: clean($0.text), status: $0.status) },
            notes: notes.map(clean),
            visitedHosts: hosts,
            provider: activeProvider,
            modelName: modelLabel,
            stepCount: stepCount
        )
        lastRecord = record
        app.history.record(record, retention: app.settings.historyRetention)
    }

    // MARK: Status text

    private func updateStatus(fromText text: String) {
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if !line.isEmpty { statusText = JSBridge.truncate(line, limit: 90) }
    }

    nonisolated static let initialPagePrefix = "Current page (already open in the browser):\n"
    nonisolated static let pageContextPrefix = "Current page context:\n"
    nonisolated static let pageContextMaxSelectionChars = 2000

    static func pageContextBlock(url: String, title: String, selectedText: String?, redactor: Redactor) -> String {
        func clean(_ s: String) -> String {
            Redactor.redactTokens(redactor.redact(s)).0
        }
        let safeURL = clean(url)
        let safeTitle = clean(title.trimmingCharacters(in: .whitespacesAndNewlines))
        var lines = ["URL: \(safeURL)"]
        if !safeTitle.isEmpty { lines.append("Title: \(safeTitle)") }
        if let raw = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let capped = raw.count > pageContextMaxSelectionChars
                ? String(raw.prefix(pageContextMaxSelectionChars)) + "…"
                : raw
            lines.append("Selected text:\n\(clean(capped))")
        }
        return pageContextPrefix + pageContent(lines.joined(separator: "\n"), source: safeURL)
    }

    static func progressText(for call: ToolCall) -> String {
        switch call.name {
        case "navigate":
            if let target = URL(string: call.input.string("url") ?? "")?.host() ?? call.input.string("url") {
                String(localized: "Opening \(target)…")
            } else {
                String(localized: "Opening page…")
            }
        case "go_back": String(localized: "Going back…")
        case "go_forward": String(localized: "Going forward…")
        case "reload": String(localized: "Reloading page…")
        case "list_tabs": String(localized: "Checking open tabs…")
        case "switch_tab": String(localized: "Switching to tab \(call.input.string("tab") ?? "")…")
        case "close_tab": String(localized: "Closing tab…")
        case "find": String(localized: "Finding elements…")
        case "snapshot": String(localized: "Looking at the page…")
        case "screenshot": String(localized: "Taking a screenshot…")
        case "extract": String(localized: "Collecting rows…")
        case "read_text": String(localized: "Reading…")
        case "click": String(localized: "Clicking…")
        case "type": call.input.bool("submit") == true ? String(localized: "Typing and submitting…") : String(localized: "Typing…")
        case "press_key":
            if let keys = call.input.string("keys") { String(localized: "Pressing \(keys)…") } else { String(localized: "Pressing a key…") }
        case "scroll":
            if let dy = call.input.double("dy"), dy < 0 { String(localized: "Scrolling up…") } else { String(localized: "Scrolling down…") }
        case "hover": String(localized: "Hovering…")
        case "select_option":
            if let opt = call.input.string("option"), !opt.isEmpty {
                String(localized: "Selecting \(JSBridge.truncate(opt, limit: 30))…")
            } else {
                String(localized: "Selecting option…")
            }
        case "eval_js": String(localized: "Running page script…")
        case "wait_for": String(localized: "Waiting for the page…")
        case "dialog": String(localized: "Answering dialog…")
        case "load_skill": String(localized: "Loading skill \(call.input.string("name") ?? "")…")
        case "update_plan": String(localized: "Updating plan…")
        case "note": String(localized: "Taking a note…")
        case "present_result_page": String(localized: "Preparing result page…")
        case "request_user_action", "request_secret": String(localized: "Waiting for you…")
        case "confirm_action", "ask_user": String(localized: "Waiting for your answer…")
        default: String(localized: "Working…")
        }
    }

    nonisolated static func stripPageWrapper(_ s: String) -> String {
        guard s.hasPrefix("<page_content") else { return s }
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        if !lines.isEmpty { lines.removeFirst() }
        if lines.last == "</page_content>" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    // MARK: Asking the user

    func ask(_ question: String, choices: [String]) async -> String? {
        await withCheckedContinuation { c in
            questionContinuation?.resume(returning: nil)
            questionContinuation = c
            pendingQuestion = UserQuestion(question: question, choices: choices)
            phase = .waitingForUser
        }
    }

    func answerQuestion(_ answer: String?) {
        pendingQuestion = nil
        if isRunning { phase = .working }
        questionContinuation?.resume(returning: answer)
        questionContinuation = nil
    }

    func confirm(_ summary: String) async -> Bool {
        let host = app?.browser.url?.host() ?? ""
        return await withCheckedContinuation { c in
            confirmationContinuation?.resume(returning: false)
            confirmationContinuation = c
            pendingConfirmation = ActionConfirmation(summary: summary, host: host)
            phase = .waitingForUser
        }
    }

    func answerConfirmation(_ approved: Bool) {
        pendingConfirmation = nil
        if isRunning { phase = .working }
        lastApprovedConfirmationStep = approved ? stepCount : nil
        transcript.append(.notice(approved ? String(localized: "You approved the action.") : String(localized: "You declined the action.")))
        confirmationContinuation?.resume(returning: approved)
        confirmationContinuation = nil
    }

    /// Uses up a recent confirm_action approval (valid for the next few steps), for the #15
    /// action gate. Returns whether one was available.
    func consumeApproval() -> Bool {
        guard let step = lastApprovedConfirmationStep, stepCount - step <= 3 else { return false }
        lastApprovedConfirmationStep = nil
        approvalUsedStep = stepCount
        return true
    }

    /// Whether a page dialog follows directly from an approved action. Covers one dialog.
    func consumeDialogFollowUp() -> Bool {
        defer { approvalUsedStep = nil }
        return approvalUsedStep.map { stepCount - $0 <= 2 } ?? false
    }

    /// The phase while a handoff is in progress (#10).
    func setWaitingForUser(_ waiting: Bool) {
        guard isRunning else { return }
        if waiting, phase != .waitingForUser { escalationCount += 1 }
        phase = waiting ? .waitingForUser : .working
    }

    private func answerPendingPrompts() {
        if questionContinuation != nil { answerQuestion(nil) }
        if confirmationContinuation != nil {
            pendingConfirmation = nil
            confirmationContinuation?.resume(returning: false)
            confirmationContinuation = nil
        }
    }
}

#if DEBUG
extension AgentSession {
    func setStatusForScreenshot(_ text: String) { statusText = text }
}
#endif
