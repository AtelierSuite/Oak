import Foundation
import Observation

/// Imported skills, stored in `Application Support/Skills/<name>/` with a JSON index (#12).
@MainActor
@Observable
final class SkillStore {
    private(set) var skills: [Skill] = []
    /// The last import error, for inline display (#13).
    var lastImportError: String?

    @ObservationIgnored let root: URL
    @ObservationIgnored private var indexURL: URL { root.appending(path: "index.json") }

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Skills", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        load()
    }

    var enabledSkills: [Skill] { skills.filter(\.enabled).sorted { $0.name < $1.name } }

    func skill(named name: String) -> Skill? { skills.first { $0.name == name } }

    // MARK: Import

    enum ImportMode { case failOnConflict, replace }

    /// Imports a folder, a `.zip` or a single `.md` file.
    @discardableResult
    func importSkill(from url: URL, mode: ImportMode = .failOnConflict) throws -> Skill {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let files = try SkillImporter.files(at: url)
        return try install(files: files, sourceFilename: url.lastPathComponent, mode: mode)
    }

    @discardableResult
    func installExample(_ example: ExampleSkill) throws -> Skill {
        try install(files: ["SKILL.md": Data(example.markdown.utf8)], sourceFilename: nil, mode: .failOnConflict)
    }

    /// Installs from in-memory files (path → data); `SKILL.md` must be among them.
    @discardableResult
    func install(files: [String: Data], sourceFilename: String?, mode: ImportMode = .failOnConflict) throws -> Skill {
        let total = files.values.reduce(0) { $0 + $1.count }
        guard total <= SkillError.maxTotalBytes else { throw SkillError.tooLarge(total) }
        guard let md = files["SKILL.md"], let text = String(data: md, encoding: .utf8) else { throw SkillError.noSkillFile }
        let parsed = try SkillParser.parse(text)
        if skill(named: parsed.name) != nil, mode != .replace { throw SkillError.conflict(parsed.name) }
        // Written beside the old copy and swapped in, so a failed import never loses it.
        let fm = FileManager.default
        let staging = root.appending(path: ".import-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        for (path, data) in files {
            let dest = staging.appending(path: try ZipArchive.safePath(path))
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest)
        }
        let folder = root.appending(path: parsed.name, directoryHint: .isDirectory)
        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: folder)
        }
        skills.removeAll { $0.name == parsed.name }
        #if DEBUG && ATELIER_SCREENSHOTS
        let importedAt = Date(timeIntervalSince1970: 1_791_100_000)
        #else
        let importedAt = Date.now
        #endif
        let skill = Skill(name: parsed.name, description: parsed.description, allowedDomains: parsed.allowedDomains,
                          argumentsHint: parsed.argumentsHint, body: parsed.body,
                          files: files.keys.filter { $0 != "SKILL.md" }.sorted(), enabled: true,
                          importedAt: importedAt, sourceFilename: sourceFilename)
        skills.append(skill)
        skills.sort { $0.name < $1.name }
        save()
        lastImportError = nil
        return skill
    }

    // MARK: CRUD

    func setEnabled(_ name: String, _ enabled: Bool) {
        guard let i = skills.firstIndex(where: { $0.name == name }) else { return }
        skills[i].enabled = enabled
        save()
    }

    func delete(_ name: String) throws {
        guard let i = skills.firstIndex(where: { $0.name == name }) else { throw SkillError.notFound(name) }
        try? FileManager.default.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
        skills.remove(at: i)
        save()
    }

    func rename(_ name: String, to newName: String) throws {
        try SkillParser.validate(name: newName)
        guard newName != name else { return }
        guard skill(named: newName) == nil else { throw SkillError.conflict(newName) }
        guard let i = skills.firstIndex(where: { $0.name == name }) else { throw SkillError.notFound(name) }
        let old = root.appending(path: name, directoryHint: .isDirectory)
        let new = root.appending(path: newName, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: old, to: new)
        let md = new.appending(path: "SKILL.md")
        if let text = try? String(contentsOf: md, encoding: .utf8) {
            try SkillParser.renaming(text, to: newName).write(to: md, atomically: true, encoding: .utf8)
        }
        skills[i].name = newName
        skills.sort { $0.name < $1.name }
        save()
    }

    func skillMarkdown(_ name: String) -> String? {
        try? String(contentsOf: root.appending(path: name).appending(path: "SKILL.md"), encoding: .utf8)
    }

    /// An extra file's text. Paths that escape the skill folder are rejected.
    func file(_ name: String, path: String) throws -> String {
        guard let skill = skill(named: name) else { throw SkillError.notFound(name) }
        let safe = try ZipArchive.safePath(path)
        guard safe == "SKILL.md" || skill.files.contains(safe) else {
            throw InputError.failed("Skill \(name) has no file \(safe). Files: \(skill.files.joined(separator: ", "))")
        }
        let folder = root.appending(path: name, directoryHint: .isDirectory).standardizedFileURL
        let url = folder.appending(path: safe).standardizedFileURL
        guard url.path.hasPrefix(folder.path + "/") else { throw SkillError.unsafePath(path) }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw InputError.failed("\(safe) isn't a text file")
        }
        return text
    }

    /// A `.zip` of the skill for sharing (#13).
    func exportZip(_ name: String) throws -> URL {
        guard let skill = skill(named: name) else { throw SkillError.notFound(name) }
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        var entries: [ZipArchive.Entry] = []
        for path in ["SKILL.md"] + skill.files {
            entries.append(ZipArchive.Entry(path: "\(name)/\(path)", data: try Data(contentsOf: folder.appending(path: path))))
        }
        let out = FileManager.default.temporaryDirectory.appending(path: "\(name).zip")
        try ZipArchive.write(entries).write(to: out)
        return out
    }

    // MARK: Prompt integration

    /// The stable system-prompt block listing enabled skills, sorted by name (#12).
    var promptIndex: String? {
        let enabled = enabledSkills
        guard !enabled.isEmpty else { return nil }
        return "Skills the user installed (follow one when relevant; read it with load_skill first):\n"
            + enabled.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
    }

    /// The first user message for `/name args` (#12).
    static func invocationMessage(_ skill: Skill, arguments: String) -> String {
        var text = "<skill name=\"\(skill.name)\">\n\(skill.body)\n</skill>"
        let args = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if !args.isEmpty { text += "\n\nArguments: \(args)" }
        return text
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        skills = ((try? decoder.decode([Skill].self, from: data)) ?? []).sorted { $0.name < $1.name }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(skills).write(to: indexURL, options: .atomic)
    }
}

/// Reads skill files from a folder, a `.zip` or a single `.md` (#12).
nonisolated enum SkillImporter {
    static func files(at url: URL) throws -> [String: Data] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw SkillError.noSkillFile }
        if isDir.boolValue { return try folderFiles(url) }
        switch url.pathExtension.lowercased() {
        case "md", "markdown":
            let data = try Data(contentsOf: url)
            guard data.count <= SkillError.maxTotalBytes else { throw SkillError.tooLarge(data.count) }
            return ["SKILL.md": data]
        case "zip":
            return try zipFiles(try Data(contentsOf: url))
        default:
            throw SkillError.unsupportedFile(url.lastPathComponent)
        }
    }

    static func zipFiles(_ data: Data) throws -> [String: Data] {
        let entries = try ZipArchive.read(data)
        return try normalize(Dictionary(entries.map { ($0.path, $0.data) }, uniquingKeysWith: { a, _ in a }))
    }

    static func folderFiles(_ url: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        var total = 0
        let base = url.standardizedFileURL.path
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                     options: [.skipsHiddenFiles]) else { throw SkillError.noSkillFile }
        for case let file as URL in e {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            total += values.fileSize ?? 0
            guard total <= SkillError.maxTotalBytes else { throw SkillError.tooLarge(total) }
            let rel = String(file.standardizedFileURL.path.dropFirst(base.count + 1))
            files[try ZipArchive.safePath(rel)] = try Data(contentsOf: file)
        }
        return try normalize(files)
    }

    /// Strips a single wrapping folder (`my-skill/SKILL.md` → `SKILL.md`).
    static func normalize(_ files: [String: Data]) throws -> [String: Data] {
        if files["SKILL.md"] != nil { return files }
        let tops = Set(files.keys.compactMap { $0.split(separator: "/").first.map(String.init) })
        if tops.count == 1, let top = tops.first, files["\(top)/SKILL.md"] != nil {
            return Dictionary(uniqueKeysWithValues: files.map { (String($0.key.dropFirst(top.count + 1)), $0.value) })
        }
        throw SkillError.noSkillFile
    }
}

/// `load_skill` (#12).
@MainActor
enum SkillTools {
    static let loadSkill = ClosureTool(ToolSpec(
        name: "load_skill",
        description: "Read an installed skill's instructions (SKILL.md), or one of its extra files. A skill's .js file can be run with eval_js by passing its contents as script.",
        inputSchema: .object(properties: [
            .init("name", .string(description: "Skill name from the skills index")),
            .init("file", .string(description: "Optional extra file path inside the skill"), required: false),
        ]),
        requiresPageLock: false)) { input, c in
        guard let store = c.app?.skills else { throw InputError.failed("No skills") }
        let name = try input.requiredString("name")
        guard let skill = store.skill(named: name), skill.enabled else { throw SkillError.notFound(name) }
        if let file = input.string("file"), !file.isEmpty, file != "SKILL.md" {
            return .text("<skill_file skill=\"\(name)\" path=\"\(file)\">\n\(try store.file(name, path: file))\n</skill_file>")
        }
        var text = "<skill name=\"\(name)\">\n\(skill.body)\n</skill>"
        if !skill.files.isEmpty { text += "\nFiles: " + skill.files.joined(separator: ", ") }
        return .text(text)
    }
}
