import Foundation

/// Parses prompt-bar input (#13). Only a leading `/` starts a command; "a/b" is plain text.
nonisolated enum SlashCommand: Equatable {
    enum Builtin: String, CaseIterable {
        case claude, stop
        var summary: String {
            switch self {
            case .claude: "Run this prompt with Claude"
            case .stop: "Stop the current task"
            }
        }
    }

    case skill(name: String, arguments: String)
    case builtin(Builtin, arguments: String)
    case unknown(name: String)
    case plain(String)
}

nonisolated enum SlashCommandParser {
    static func parse(_ input: String, skillNames: Set<String>) -> SlashCommand {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/"), text.count > 1 else { return .plain(text) }
        let body = text.dropFirst()
        let name = String(body.prefix { !$0.isWhitespace })
        let args = String(body.dropFirst(name.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else { return .plain(text) }
        if let b = SlashCommand.Builtin(rawValue: name) { return .builtin(b, arguments: args) }
        if skillNames.contains(name) { return .skill(name: name, arguments: args) }
        return .unknown(name: name)
    }

    /// The command being typed, if the input is `/partial` with no space yet.
    static func partialCommand(_ input: String) -> String? {
        guard input.hasPrefix("/"), !input.contains(where: \.isWhitespace) else { return nil }
        return String(input.dropFirst())
    }

    /// Fuzzy (subsequence) match score; nil when `query` doesn't match. Lower is better.
    static func fuzzyScore(_ query: String, in candidate: String) -> Int? {
        let q = query.lowercased(), c = candidate.lowercased()
        if q.isEmpty { return 0 }
        if c.hasPrefix(q) { return 0 }
        if c.contains(q) { return 1 }
        var score = 2
        var idx = c.startIndex
        for ch in q {
            guard let found = c[idx...].firstIndex(of: ch) else { return nil }
            score += c.distance(from: idx, to: found)
            idx = c.index(after: found)
        }
        return score
    }
}
