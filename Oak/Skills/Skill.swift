import Foundation

/// A user-installed skill (Agent Skills format: `SKILL.md` + optional files) (#12).
nonisolated struct Skill: Identifiable, Hashable, Sendable, Codable {
    enum ModelPreference: String, Codable, Sendable, CaseIterable {
        case auto, apple, claude
    }

    var name: String
    var description: String
    var allowedDomains: [String]
    var model: ModelPreference
    var argumentsHint: String?
    /// The SKILL.md body without frontmatter.
    var body: String
    /// Extra files, relative to the skill folder (excluding SKILL.md).
    var files: [String]
    var enabled: Bool
    var importedAt: Date
    var sourceFilename: String?

    var id: String { name }
}

nonisolated enum SkillError: Error, Equatable, LocalizedError {
    case missingFrontmatter
    case missingField(String)
    case invalidName(String)
    case reservedName(String)
    case descriptionTooLong(Int)
    case tooLarge(Int)
    case noSkillFile
    case unsafePath(String)
    case unsupportedFile(String)
    case invalidArchive(String)
    case conflict(String)
    case notFound(String)

    static let maxTotalBytes = 2 * 1024 * 1024

    var errorDescription: String? {
        switch self {
        case .missingFrontmatter: "SKILL.md must start with YAML frontmatter between --- lines."
        case .missingField(let f): "The frontmatter is missing '\(f)'."
        case .invalidName(let n): "'\(n)' isn't a valid skill name. Use lowercase letters, digits and hyphens (up to 64 characters), starting with a letter or digit."
        case .reservedName(let n): "'\(n)' is reserved. Choose another name."
        case .descriptionTooLong(let n): "The description is \(n) characters; the limit is 1024."
        case .tooLarge(let n): "The skill is \(ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)); the limit is 2 MB."
        case .noSkillFile: "No SKILL.md found. A skill is a folder (or .zip) containing SKILL.md, or a single .md file."
        case .unsafePath(let p): "The archive contains an unsafe path: \(p)"
        case .unsupportedFile(let f): "Oak can import a folder, a .zip or a .md file, not \(f)."
        case .invalidArchive(let m): "The .zip file couldn't be read: \(m)"
        case .conflict(let n): "A skill named '\(n)' already exists."
        case .notFound(let n): "No skill named '\(n)'."
        }
    }
}

/// Parses SKILL.md (#12).
nonisolated enum SkillParser {
    static let reservedNames: Set<String> = ["claude", "help", "settings", "skills", "stop"]
    static let namePattern = try! NSRegularExpression(pattern: "^[a-z0-9][a-z0-9-]{0,63}$")

    struct Parsed: Equatable {
        var name: String
        var description: String
        var allowedDomains: [String]
        var model: Skill.ModelPreference
        var argumentsHint: String?
        var body: String
    }

    static func parse(_ text: String) throws -> Parsed {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            throw SkillError.missingFrontmatter
        }
        let fields = frontmatter(Array(lines[1..<end]))
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        guard let name = fields["name"]?.scalar, !name.isEmpty else { throw SkillError.missingField("name") }
        try validate(name: name)
        guard let description = fields["description"]?.scalar, !description.isEmpty else { throw SkillError.missingField("description") }
        guard description.count <= 1024 else { throw SkillError.descriptionTooLong(description.count) }
        let model = fields["model"]?.scalar.flatMap { Skill.ModelPreference(rawValue: $0.lowercased()) } ?? .auto
        let domains = (fields["allowed-domains"]?.list ?? fields["allowed-domains"]?.scalar.map { [$0] } ?? [])
            .map { $0.lowercased() }.filter { !$0.isEmpty }
        return Parsed(name: name, description: description, allowedDomains: domains, model: model,
                      argumentsHint: fields["arguments"]?.scalar, body: body)
    }

    static func validate(name: String) throws {
        let range = NSRange(name.startIndex..., in: name)
        guard namePattern.firstMatch(in: name, range: range) != nil else { throw SkillError.invalidName(name) }
        guard !reservedNames.contains(name) else { throw SkillError.reservedName(name) }
    }

    // MARK: Minimal YAML (flat keys, scalars, inline and block lists)

    enum Value: Equatable {
        case scalar(String)
        case list([String])
        var scalar: String? { if case .scalar(let s) = self { s } else { nil } }
        var list: [String]? { if case .list(let l) = self { l } else { nil } }
    }

    static func frontmatter(_ lines: [String]) -> [String: Value] {
        var out: [String: Value] = [:]
        var currentListKey: String?
        for raw in lines {
            let line = stripComment(raw)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- "), let key = currentListKey {
                var l = out[key]?.list ?? []
                l.append(unquote(String(trimmed.dropFirst(2))))
                out[key] = .list(l)
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                currentListKey = key
                out[key] = .list([])
            } else if value.hasPrefix("[") && value.hasSuffix("]") {
                currentListKey = nil
                let inner = value.dropFirst().dropLast()
                out[key] = .list(inner.split(separator: ",").map { unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty })
            } else {
                currentListKey = nil
                out[key] = .scalar(unquote(value))
            }
        }
        return out
    }

    private static func stripComment(_ line: String) -> String {
        // A '#' starts a comment when outside quotes and preceded by whitespace (or at the start).
        var inSingle = false, inDouble = false
        var prev: Character = " "
        for (i, ch) in zip(line.indices, line) {
            if ch == "'" && !inDouble { inSingle.toggle() }
            if ch == "\"" && !inSingle { inDouble.toggle() }
            if ch == "#" && !inSingle && !inDouble && prev.isWhitespace { return String(line[..<i]) }
            prev = ch
        }
        return line
    }

    private static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    /// Rewrites the `name:` line of SKILL.md (used by rename).
    static func renaming(_ text: String, to newName: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return text }
        for i in 1..<lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "---" { break }
            if lines[i].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("name:") {
                lines[i] = "name: \(newName)"
                break
            }
        }
        return lines.joined(separator: "\n")
    }
}
