import Foundation
import Observation

/// The provider-agnostic agent loop (#7). This is a stub that drives the UI until #7 lands.
@MainActor
@Observable
final class AgentSession {
    enum Phase: Equatable {
        case idle
        case working
        case waitingForUser
        case error(String)
    }

    weak var app: AppModel?

    private(set) var phase: Phase = .idle
    /// The latest one-line progress update ("Opening search results…").
    private(set) var statusText: String = ""
    /// The final answer of the last task, shown in a card above the bottom bar.
    var finalAnswer: String?
    let transcript = Transcript()
    private(set) var activeProvider: ProviderID?

    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .working, .waitingForUser: true
        default: false
        }
    }

    init() {}

    func start(prompt: String) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning else { return }
        transcript.clear()
        transcript.append(.userPrompt(prompt))
        finalAnswer = nil
        phase = .working
        statusText = "Thinking…"
        app?.arbiter.beginTask()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            let answer = "The agent isn't connected yet. You asked: **\(prompt)**"
            self.transcript.append(.answer(answer))
            self.finish(answer: answer)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if isRunning {
            transcript.append(.notice("Stopped by the user."))
        }
        phase = .idle
        statusText = "Stopped"
        app?.arbiter.endTask()
    }

    private func finish(answer: String?) {
        finalAnswer = answer
        phase = .idle
        statusText = answer == nil ? "" : "Done"
        task = nil
        app?.arbiter.endTask()
    }
}
