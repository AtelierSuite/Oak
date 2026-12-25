import Foundation

nonisolated struct SkillDraft: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var description: String
    var allowedDomains: [String]
    var body: String

    init(id: UUID = UUID(), name: String, description: String, allowedDomains: [String], body: String) {
        self.id = id
        self.name = name
        self.description = description
        self.allowedDomains = allowedDomains
        self.body = body
    }

    static func from(record: TaskRecord, existingNames: Set<String> = []) -> SkillDraft {
        let baseName = slug(from: record.prompt)
        let uniqueName = deduplicated(baseName, existing: existingNames)
        let summary = compactSummary(from: record.prompt)
        let domains = uniqueDomains(from: record.visitedHosts)
        let body = draftBody(from: record)
        return SkillDraft(name: uniqueName, description: summary, allowedDomains: domains, body: body)
    }

    func renderMarkdown() -> String {
        var lines = [
            "---",
            "name: \(name.trimmingCharacters(in: .whitespacesAndNewlines))",
            "description: \(Self.yamlScalar(description.trimmingCharacters(in: .whitespacesAndNewlines)))",
        ]
        let domains = allowedDomains.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        if !domains.isEmpty {
            lines.append("allowed-domains:")
            for d in domains {
                lines.append("  - \(d)")
            }
        }
        lines.append("---")
        lines.append("")
        lines.append(body.trimmingCharacters(in: .whitespacesAndNewlines))
        return lines.joined(separator: "\n") + "\n"
    }

    static func slug(from prompt: String) -> String {
        let lowered = prompt.lowercased()
        var result = ""
        var lastWasDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                if scalar.isASCII {
                    result.append(Character(scalar))
                    lastWasDash = false
                }
            } else if !result.isEmpty, !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
            if result.count >= 40 { break }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if result.isEmpty || SkillParser.reservedNames.contains(result) {
            return "saved-task"
        }
        return result
    }

    private static func deduplicated(_ base: String, existing: Set<String>) -> String {
        if !existing.contains(base) && !SkillParser.reservedNames.contains(base) { return base }
        for n in 2...999 {
            let suffix = "-\(n)"
            let prefix = String(base.prefix(64 - suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let candidate = (prefix.isEmpty ? "saved-task" : prefix) + suffix
            if !existing.contains(candidate) && !SkillParser.reservedNames.contains(candidate) {
                return candidate
            }
        }
        return base
    }

    private static func compactSummary(from prompt: String) -> String {
        let oneLine = prompt.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if oneLine.isEmpty { return "Repeatable browser task" }
        return oneLine.count > 200 ? String(oneLine.prefix(197)) + "…" : oneLine
    }

    private static func uniqueDomains(from hosts: [String]) -> [String] {
        var out: [String] = []
        for raw in hosts {
            let host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !host.isEmpty, !out.contains(host) else { continue }
            out.append(host)
        }
        return out
    }

    private static func draftBody(from record: TaskRecord) -> String {
        var lines: [String] = [
            "# Goal",
            "",
            record.prompt,
            "",
            "## Steps",
            "",
        ]
        var stepLines: [String] = []
        for step in record.steps {
            guard case .toolCall(let name, let input, _, let isError) = step.kind, !isError else { continue }
            if let summary = describeToolStep(name: name, input: input) {
                stepLines.append(summary)
            }
        }
        if stepLines.isEmpty, !record.plan.isEmpty {
            stepLines = record.plan.map(\.text)
        }
        if stepLines.isEmpty {
            stepLines.append("Follow the user's goal on the current site and confirm the final result.")
        }
        for (idx, step) in stepLines.enumerated() {
            lines.append("\(idx + 1). \(step)")
        }
        return lines.joined(separator: "\n")
    }

    private static func describeToolStep(name: String, input: String) -> String? {
        let parsed = (try? JSONValue.parse(input))?.objectValue
        switch name {
        case "navigate":
            if let url = parsed?["url"]?.stringValue { return "Open `\(url)`." }
            return "Navigate to the target page."
        case "click":
            return "Click the matching control on the page."
        case "type":
            if let text = parsed?["text"]?.stringValue {
                let submit = parsed?["submit"]?.boolValue == true ? " and submit" : ""
                return "Type `\(text)` into the target field\(submit)."
            }
            return "Fill in the required input field."
        case "select_option":
            if let opt = parsed?["option"]?.stringValue { return "Select \"\(opt)\"." }
            return "Select the matching option."
        case "find":
            if let text = parsed?["text"]?.stringValue ?? parsed?["name"]?.stringValue {
                return "Find the element matching \"\(text)\"."
            }
            return nil
        case "extract":
            if let kind = parsed?["kind"]?.stringValue { return "Extract the page's \(kind) data." }
            return "Extract structured items from the page."
        case "read_text":
            return "Read the relevant page content."
        case "confirm_action":
            if let summary = parsed?["summary"]?.stringValue { return "Ask for user confirmation before: \(summary)." }
            return "Ask the user to confirm before irreversible actions."
        case "request_secret":
            return "Request any needed password or code through the secure form (`request_secret`)."
        case "request_user_action":
            return "Hand control to the user if a passkey, CAPTCHA or manual gesture is required."
        case "present_result_page":
            return "Present the final findings as a formatted Markdown result page."
        case "snapshot", "wait_for", "scroll", "update_plan", "note", "list_tabs", "switch_tab", "close_tab":
            return nil
        default:
            return nil
        }
    }

    private static func yamlScalar(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
