import Foundation
import Observation

nonisolated struct TaskRecord: Identifiable, Equatable, Hashable, Sendable, Codable {
    let id: UUID
    let prompt: String
    let startedAt: Date
    let finishedAt: Date
    let succeeded: Bool
    let finalAnswer: String?
    let steps: [TranscriptStep]
    let plan: [PlanItem]
    let notes: [String]
    let visitedHosts: [String]
    let provider: ProviderID?
    let modelName: String?
    let stepCount: Int

    init(id: UUID = UUID(),
         prompt: String,
         startedAt: Date,
         finishedAt: Date = .now,
         succeeded: Bool,
         finalAnswer: String?,
         steps: [TranscriptStep],
         plan: [PlanItem] = [],
         notes: [String] = [],
         visitedHosts: [String] = [],
         provider: ProviderID? = nil,
         modelName: String? = nil,
         stepCount: Int = 0) {
        self.id = id
        self.prompt = prompt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.succeeded = succeeded
        self.finalAnswer = finalAnswer
        self.steps = steps
        self.plan = plan
        self.notes = notes
        self.visitedHosts = visitedHosts
        self.provider = provider
        self.modelName = modelName
        self.stepCount = stepCount
    }
}

@MainActor
@Observable
final class TaskHistoryStore {
    static let maxRecords = 200

    private(set) var records: [TaskRecord] = []

    @ObservationIgnored let root: URL
    @ObservationIgnored private var storeURL: URL { root.appending(path: "history.json") }

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "TaskHistory", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        load()
    }

    func record(_ item: TaskRecord, retention: TaskHistoryRetention, now: Date = .now) {
        guard retention != .off else { return }
        records.insert(item, at: 0)
        applyPruning(retention: retention, now: now)
        save()
    }

    func prune(retention: TaskHistoryRetention, now: Date = .now) {
        let before = records.count
        applyPruning(retention: retention, now: now)
        if records.count != before { save() }
    }

    func delete(id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        records = []
        save()
    }

    func filtered(query: String) -> [TaskRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return records }
        return records.filter { record in
            record.prompt.localizedStandardContains(q)
                || (record.finalAnswer?.localizedStandardContains(q) ?? false)
                || record.visitedHosts.contains { $0.localizedStandardContains(q) }
                || (record.modelName?.localizedStandardContains(q) ?? false)
        }
    }

    static func sanitizedSteps(_ steps: [TranscriptStep], redactor: Redactor) -> [TranscriptStep] {
        func clean(_ text: String) -> String {
            Redactor.redactTokens(redactor.redact(text)).0
        }
        return steps.map { step in
            var copy = step
            switch step.kind {
            case .userPrompt(let t): copy.kind = .userPrompt(clean(t))
            case .thought(let t): copy.kind = .thought(clean(t))
            case .toolCall(let name, let input, let result, let isError):
                if name == "request_secret" {
                    copy.kind = .toolCall(name: name, input: "", result: isError ? clean(result) : "Secret handled securely", isError: isError)
                } else {
                    copy.kind = .toolCall(name: name, input: clean(input), result: clean(result), isError: isError)
                }
            case .handoff(let t): copy.kind = .handoff(clean(t))
            case .notice(let t): copy.kind = .notice(clean(t))
            case .error(let t): copy.kind = .error(clean(t))
            case .answer(let t): copy.kind = .answer(clean(t))
            }
            return copy
        }
    }

    private func applyPruning(retention: TaskHistoryRetention, now: Date) {
        if let days = retention.days, days > 0 {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now.addingTimeInterval(-Double(days) * 86_400)
            records.removeAll { $0.finishedAt < cutoff }
        }
        if records.count > Self.maxRecords {
            records = Array(records.prefix(Self.maxRecords))
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = ((try? decoder.decode([TaskRecord].self, from: data)) ?? []).sorted { $0.finishedAt > $1.finishedAt }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(records).write(to: storeURL, options: .atomic)
    }
}
