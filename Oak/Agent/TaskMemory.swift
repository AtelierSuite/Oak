import Foundation

nonisolated struct PlanItem: Identifiable, Equatable, Hashable, Sendable, Codable {
    enum Status: String, CaseIterable, Sendable, Codable {
        case pending
        case inProgress = "in_progress"
        case completed

        init?(parsing raw: String) {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "pending", "todo": self = .pending
            case "in_progress", "in-progress", "active", "doing": self = .inProgress
            case "completed", "done": self = .completed
            default: return nil
            }
        }

        var marker: String {
            switch self {
            case .pending: "[ ]"
            case .inProgress: "[>]"
            case .completed: "[x]"
            }
        }
    }

    var id: UUID
    var text: String
    var status: Status

    init(id: UUID = UUID(), text: String, status: Status = .pending) {
        self.id = id
        self.text = text
        self.status = status
    }
}

nonisolated struct TaskMemory: Equatable, Sendable {
    static let scratchpadPrefix = "Task plan and notes (saved by you; preserved across context trimming):\n"
    static let maxPlanItems = 20
    static let maxNotes = 40
    static let maxItemChars = 200
    static let maxNoteChars = 500
    static let maxScratchpadChars = 4000

    private(set) var plan: [PlanItem] = []
    private(set) var notes: [String] = []

    var isEmpty: Bool { plan.isEmpty && notes.isEmpty }

    mutating func updatePlan(_ items: [PlanItem], sanitize: (String) -> String) {
        var cleaned: [PlanItem] = []
        for item in items.prefix(Self.maxPlanItems) {
            let text = sanitize(item.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let clipped = text.count > Self.maxItemChars ? String(text.prefix(Self.maxItemChars)) + "…" : text
            cleaned.append(PlanItem(id: item.id, text: clipped, status: item.status))
        }
        plan = cleaned
    }

    @discardableResult
    mutating func appendNote(_ raw: String, sanitize: (String) -> String) -> Bool {
        let text = sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let clipped = text.count > Self.maxNoteChars ? String(text.prefix(Self.maxNoteChars)) + "…" : text
        notes.append(clipped)
        if notes.count > Self.maxNotes {
            notes.removeFirst(notes.count - Self.maxNotes)
        }
        return true
    }

    mutating func clear() {
        plan = []
        notes = []
    }

    func renderedBlock(maxChars: Int = TaskMemory.maxScratchpadChars) -> String? {
        guard !isEmpty else { return nil }
        var sections: [String] = []
        if !plan.isEmpty {
            let lines = plan.map { "- \($0.status.marker) \($0.text)" }
            sections.append("Plan:\n" + lines.joined(separator: "\n"))
        }
        if !notes.isEmpty {
            let planLen = sections.first?.count ?? 0
            let headerReserve = Self.scratchpadPrefix.count + 16
            let budget = max(maxChars - planLen - headerReserve, 200)
            var kept: [String] = []
            var used = 0
            for note in notes.reversed() {
                let line = "- " + note.replacingOccurrences(of: "\n", with: " ")
                if used + line.count + 1 > budget, !kept.isEmpty { break }
                kept.append(line)
                used += line.count + 1
            }
            sections.append("Notes:\n" + kept.reversed().joined(separator: "\n"))
        }
        return Self.scratchpadPrefix + sections.joined(separator: "\n\n")
    }

    static func parsePlanItems(from value: JSONValue?) -> [PlanItem]? {
        guard let array = value?.arrayValue else { return nil }
        var items: [PlanItem] = []
        for entry in array {
            guard let text = entry.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty,
                  let statusRaw = entry.string("status"),
                  let status = PlanItem.Status(parsing: statusRaw) else { continue }
            items.append(PlanItem(text: text, status: status))
        }
        return items
    }
}

@MainActor
enum TaskMemoryTools {
    static func all() -> [any AgentTool] { [updatePlan, note] }

    static let updatePlan = ClosureTool(ToolSpec(
        name: "update_plan",
        description: "Create or update your task checklist. Shown to the user in the top bar and preserved across context trimming.",
        inputSchema: .object(properties: [
            .init("items", .array(items: .object(properties: [
                .init("text", .string(description: "Short step description")),
                .init("status", .string(description: "Step status", enumValues: ["pending", "in_progress", "completed"])),
            ]), description: "Ordered list of plan items")),
        ]),
        requiresPageLock: false)) { input, c in
        guard let session = c.app?.session else { throw InputError.failed("No session") }
        guard let items = TaskMemory.parsePlanItems(from: input["items"]) else {
            throw InputError.failed("Pass an array of {text, status} items")
        }
        session.updatePlan(items)
        let done = session.plan.filter { $0.status == .completed }.count
        return .text("Plan updated (\(done)/\(session.plan.count) completed).")
    }

    static let note = ClosureTool(ToolSpec(
        name: "note",
        description: "Append a finding or fact to your task scratchpad so it survives context trimming. Never store passwords, codes or secrets.",
        inputSchema: .object(properties: [
            .init("text", .string(description: "Short finding or fact to keep in memory")),
        ]),
        requiresPageLock: false)) { input, c in
        guard let session = c.app?.session else { throw InputError.failed("No session") }
        let text = try input.requiredString("text")
        guard session.appendNote(text) else {
            throw InputError.failed("Note text cannot be empty")
        }
        return .text("Saved note (\(session.notes.count) total).")
    }
}
