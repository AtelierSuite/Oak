import Foundation
import Observation

/// One step in the user-visible transcript of a task (#7).
///
/// Never stores secrets: tool inputs and results are redacted before they get here (#11).
nonisolated struct TranscriptStep: Identifiable, Equatable, Hashable, Sendable, Codable {
    enum Kind: Equatable, Hashable, Sendable, Codable {
        case userPrompt(String)
        case thought(String)
        case toolCall(name: String, input: String, result: String, isError: Bool)
        case handoff(String)
        case notice(String)
        case error(String)
        case answer(String)
    }

    let id: UUID
    let date: Date
    var kind: Kind
    var provider: ProviderID?

    init(_ kind: Kind, provider: ProviderID? = nil, date: Date = .now, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.date = date
    }
}

/// The transcript of the latest task. Kept in memory only.
@MainActor
@Observable
final class Transcript {
    private(set) var steps: [TranscriptStep] = []

    func append(_ step: TranscriptStep) { steps.append(step) }

    func append(_ kind: TranscriptStep.Kind, provider: ProviderID? = nil) {
        #if DEBUG && ATELIER_SCREENSHOTS
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9, minute: 40))!
        let date = start.addingTimeInterval(Double(steps.count) * 12)
        steps.append(TranscriptStep(kind, provider: provider, date: date))
        #else
        steps.append(TranscriptStep(kind, provider: provider))
        #endif
    }

    func completeToolCall(index: Int, result: String, isError: Bool) {
        guard steps.indices.contains(index),
              case .toolCall(let name, let input, _, _) = steps[index].kind else { return }
        steps[index].kind = .toolCall(name: name, input: input, result: result, isError: isError)
    }

    func clear() { steps = [] }

    var isEmpty: Bool { steps.isEmpty }
}
