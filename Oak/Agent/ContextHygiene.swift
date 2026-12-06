import Foundation

/// Keeps only the most recent screenshots and snapshots in the conversation (#7).
///
/// Older ones are replaced with "[… elided]". Elision happens in batches (once `slack` extra
/// items have piled up), so the conversation prefix only changes occasionally and Claude's
/// prompt cache keeps hitting between batches; everything else is append-only.
nonisolated struct ContextHygiene: Sendable {
    var keepScreenshots = 2
    var keepSnapshots = 3
    var slack = 2

    static let snapshotElided = "[snapshot elided]"
    static let screenshotElided = "[screenshot elided]"
    static let navigationSnapshotTools: Set<String> = ["navigate", "go_back", "go_forward", "reload", "switch_tab"]

    func apply(to conversation: inout AgentConversation, toolNames: [String: String]) {
        var screenshots: [(Int, Int)] = []
        var snapshots: [(Int, Int, Bool)] = []
        for (m, message) in conversation.messages.enumerated() {
            for (b, block) in message.content.enumerated() {
                guard case .toolResult(let r) = block else { continue }
                let name = toolNames[r.callID]
                if r.content.contains(where: { if case .image = $0 { true } else { false } }) {
                    screenshots.append((m, b))
                } else if name == "snapshot", r.joinedText != Self.snapshotElided, !r.isError {
                    snapshots.append((m, b, false))
                } else if let name, Self.navigationSnapshotTools.contains(name), !r.isError,
                          r.joinedText.contains("<page_content") {
                    snapshots.append((m, b, true))
                }
            }
        }
        if screenshots.count > keepScreenshots + slack {
            for (m, b) in screenshots.dropLast(keepScreenshots) {
                elide(&conversation, m, b) { r in
                    r.content = r.content.map { if case .image = $0 { .text(Self.screenshotElided) } else { $0 } }
                }
            }
        }
        if snapshots.count > keepSnapshots + slack {
            for (m, b, keepHeader) in snapshots.dropLast(keepSnapshots) {
                elide(&conversation, m, b) { r in
                    if keepHeader, let range = r.joinedText.range(of: "<page_content") {
                        let header = r.joinedText[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                        r.content = [.text(header.isEmpty ? Self.snapshotElided : header + "\n" + Self.snapshotElided)]
                    } else {
                        r.content = [.text(Self.snapshotElided)]
                    }
                }
            }
        }
    }

    private func elide(_ c: inout AgentConversation, _ m: Int, _ b: Int, _ change: (inout ToolResult) -> Void) {
        guard case .toolResult(var r) = c.messages[m].content[b] else { return }
        change(&r)
        c.messages[m].content[b] = .toolResult(r)
    }
}
