import Foundation
import Testing
@testable import Oak

struct SkillParserTests {
    @Test func parsesAValidSkill() throws {
        let p = try SkillParser.parse("""
            ---
            name: order-groceries   # comment
            description: "Re-order my usual groceries"
            allowed-domains:
              - shop.example.com
              - 'cdn.example.com'
            model: claude
            arguments: "<item list>"
            ---
            # Instructions
            Do it.
            """)
        #expect(p.name == "order-groceries")
        #expect(p.description == "Re-order my usual groceries")
        #expect(p.allowedDomains == ["shop.example.com", "cdn.example.com"])
        #expect(p.argumentsHint == "<item list>")
        #expect(p.body == "# Instructions\nDo it.")
    }

    @Test func inlineListsAndDefaults() throws {
        let p = try SkillParser.parse("---\nname: a1\ndescription: d\nallowed-domains: [x.com, y.com]\n---\nbody")
        #expect(p.allowedDomains == ["x.com", "y.com"])
    }

    @Test func readsBlockScalarDescriptions() throws {
        func description(_ yaml: String) throws -> String {
            let p = try SkillParser.parse("---\nname: a1\n\(yaml)\narguments: x\n---\nbody")
            #expect(p.argumentsHint == "x")
            return p.description
        }
        #expect(try description("description: >-\n  Compares prices: finds the\n  cheapest one # not a comment\n\n  Then stops.")
                == "Compares prices: finds the cheapest one # not a comment\nThen stops.")
        #expect(try description("description: |\n    One\n      Two\n") == "One\n  Two")
        #expect(throws: SkillError.missingField("description")) { _ = try description("description: >") }
    }

    @Test func rejectsMissingFrontmatter() {
        #expect(throws: SkillError.missingFrontmatter) { _ = try SkillParser.parse("# Just markdown") }
        #expect(throws: SkillError.missingField("description")) { _ = try SkillParser.parse("---\nname: ok\n---\n") }
    }

    @Test func rejectsBadAndReservedNames() {
        for bad in ["Order", "-x", "has space", "a_b", String(repeating: "a", count: 65)] {
            #expect(throws: SkillError.invalidName(bad)) { _ = try SkillParser.parse("---\nname: \(bad)\ndescription: d\n---\n") }
        }
        #expect(throws: SkillError.reservedName("claude")) { _ = try SkillParser.parse("---\nname: claude\ndescription: d\n---\n") }
        #expect(throws: SkillError.descriptionTooLong(1025)) {
            _ = try SkillParser.parse("---\nname: ok\ndescription: \(String(repeating: "x", count: 1025))\n---\n")
        }
    }

    @Test func sampleSkillParses() throws {
        // examples/skills/hello-oak/SKILL.md (copied at test time by path).
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "examples/skills/hello-oak/SKILL.md")
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            #expect(try SkillParser.parse(text).name == "hello-oak")
        }
    }
}

struct ZipTests {
    @Test func readsADeflatedZipWithANestedFolder() throws {
        let url = try #require(Bundle(for: FixtureBundleToken.self).url(forResource: "deflated-skill", withExtension: "zip"))
        let files = try SkillImporter.zipFiles(try Data(contentsOf: url))
        #expect(Set(files.keys) == ["SKILL.md", "scripts/cart.js", "list.json"])
        #expect(String(data: files["scripts/cart.js"]!, encoding: .utf8)?.hasPrefix("// helper") == true)
    }

    @Test func roundTripsStoredZips() throws {
        let entries = [ZipArchive.Entry(path: "s/SKILL.md", data: Data("hi".utf8)), ZipArchive.Entry(path: "s/a/b.txt", data: Data("x".utf8))]
        #expect(try ZipArchive.read(ZipArchive.write(entries)) == entries)
        #expect(ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func rejectsZipSlip() {
        for evil in ["../evil.md", "a/../../evil", "/etc/passwd", "a\\..\\b"] {
            let zip = ZipArchive.write([ZipArchive.Entry(path: evil, data: Data("x".utf8))])
            #expect(throws: SkillError.self) { _ = try ZipArchive.read(zip) }
        }
    }

    @Test func rejectsOversizedSkills() throws {
        let big = Data(count: SkillError.maxTotalBytes + 1)
        let zip = ZipArchive.write([ZipArchive.Entry(path: "SKILL.md", data: Data("---\nname: a\ndescription: b\n---".utf8)),
                                    ZipArchive.Entry(path: "big.bin", data: big)])
        #expect(throws: SkillError.tooLarge(SkillError.maxTotalBytes + 1 + 30)) { _ = try ZipArchive.read(zip) }
    }
}

@MainActor
@Suite(.serialized)
struct SkillStoreTests {
    func makeStore() -> SkillStore {
        SkillStore(root: FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)"))
    }

    func md(_ name: String, _ desc: String = "Does things") -> [String: Data] {
        ["SKILL.md": Data("---\nname: \(name)\ndescription: \(desc)\n---\nStep 1.".utf8), "helper.js": Data("return 1;".utf8)]
    }

    @Test func importEnableDisableAndPromptIndex() throws {
        let store = makeStore()
        try store.install(files: md("zeta"), sourceFilename: nil)
        try store.install(files: md("alpha", "First"), sourceFilename: nil)
        #expect(store.promptIndex == "Skills the user installed (follow one when relevant; read it with load_skill first):\n- alpha: First\n- zeta: Does things")
        store.setEnabled("zeta", false)
        #expect(store.promptIndex?.contains("zeta") == false)
        #expect(store.promptIndex?.contains("alpha") == true)
        // Persisted.
        let reloaded = SkillStore(root: store.root)
        #expect(reloaded.skills.map(\.name) == ["alpha", "zeta"])
        #expect(reloaded.skill(named: "zeta")?.enabled == false)
    }

    @Test func conflictsReplaceRenameAndDelete() throws {
        let store = makeStore()
        try store.install(files: md("dup"), sourceFilename: nil)
        #expect(throws: SkillError.conflict("dup")) { try store.install(files: md("dup"), sourceFilename: nil) }
        try store.install(files: md("dup", "Replaced"), sourceFilename: nil, mode: .replace)
        #expect(store.skill(named: "dup")?.description == "Replaced")
        try store.install(files: md("other"), sourceFilename: nil)
        #expect(throws: SkillError.conflict("other")) { try store.rename("dup", to: "other") }
        try store.rename("dup", to: "renamed")
        #expect(store.skillMarkdown("renamed")?.contains("name: renamed") == true)
        #expect(store.skill(named: "dup") == nil)
        try store.delete("renamed")
        #expect(store.skill(named: "renamed") == nil)
    }

    @Test func aFailedReplaceKeepsTheInstalledSkill() throws {
        let store = makeStore()
        try store.install(files: md("dup", "Mine"), sourceFilename: nil)
        var bad = md("dup", "Theirs")
        bad["../evil.js"] = Data("x".utf8)
        #expect(throws: SkillError.unsafePath("../evil.js")) { try store.install(files: bad, sourceFilename: nil, mode: .replace) }
        #expect(store.skill(named: "dup")?.description == "Mine")
        #expect(store.skillMarkdown("dup")?.contains("Mine") == true)
        #expect(try store.file("dup", path: "helper.js") == "return 1;")
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted() == ["dup", "index.json"])
        #expect(!FileManager.default.fileExists(atPath: store.root.deletingLastPathComponent().appending(path: "evil.js").path))
    }

    @Test func openingAFileAsksBeforeReplacing() throws {
        let store = makeStore()
        try store.install(files: md("dup", "Mine"), sourceFilename: nil)
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-sk-\(UUID().uuidString)")!),
                           browser: BrowserEngine(dataStore: .nonPersistent()), skills: store)
        let file = FileManager.default.temporaryDirectory.appending(path: "dup-\(UUID().uuidString).md")
        try Data("---\nname: dup\ndescription: Theirs\n---\nx".utf8).write(to: file)
        app.importSkill(from: file)
        #expect(store.skill(named: "dup")?.description == "Mine")
        #expect(app.skillConflict == AppModel.SkillConflict(url: file, name: "dup"))
        #expect(app.presentedSheet == .skills)
        #expect(app.session.finalAnswer == nil)
    }

    @Test func importsFromDisk() throws {
        let store = makeStore()
        let dir = FileManager.default.temporaryDirectory.appending(path: "src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "folder-skill"), withIntermediateDirectories: true)
        try Data("---\nname: folder-skill\ndescription: d\n---\nx".utf8).write(to: dir.appending(path: "folder-skill/SKILL.md"))
        try store.importSkill(from: dir.appending(path: "folder-skill"))
        let single = dir.appending(path: "single.md")
        try Data("---\nname: single\ndescription: d\n---\nx".utf8).write(to: single)
        try store.importSkill(from: single)
        let zipURL = try #require(Bundle(for: FixtureBundleToken.self).url(forResource: "deflated-skill", withExtension: "zip"))
        let skill = try store.importSkill(from: zipURL)
        #expect(skill.allowedDomains == ["shop.example.com", "cdn.example.com"])
        #expect(skill.files == ["list.json", "scripts/cart.js"])
        #expect(store.skills.map(\.name) == ["folder-skill", "order-groceries", "single"])
        #expect(throws: SkillError.unsupportedFile("x.pdf")) {
            try Data().write(to: dir.appending(path: "x.pdf")); try store.importSkill(from: dir.appending(path: "x.pdf"))
        }
    }

    @Test func loadSkillReadsBodyAndFilesAndBlocksTraversal() async throws {
        let store = makeStore()
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-sk-\(UUID().uuidString)")!),
                           browser: BrowserEngine(dataStore: .nonPersistent()), skills: store)
        try store.install(files: md("helper"), sourceFilename: nil)
        let ctx = ToolContext(callID: "c", app: app)
        let body = try await SkillTools.loadSkill.run(["name": "helper"], context: ctx)
        #expect(body.joinedText.contains("<skill name=\"helper\">\nStep 1.\n</skill>"))
        #expect(body.joinedText.contains("Files: helper.js"))
        let file = try await SkillTools.loadSkill.run(["name": "helper", "file": "helper.js"], context: ctx)
        #expect(file.joinedText.contains("return 1;"))
        await #expect(throws: (any Error).self) { _ = try await SkillTools.loadSkill.run(["name": "helper", "file": "../index.json"], context: ctx) }
        await #expect(throws: (any Error).self) { _ = try await SkillTools.loadSkill.run(["name": "helper", "file": "/etc/hosts"], context: ctx) }
        // The index is part of the system prompt as a separate block.
        #expect(app.systemPrompt.contains(ClaudeRequestBuilder.systemSectionBreak + "Skills the user installed"))
        store.setEnabled("helper", false)
        #expect(app.systemPrompt == SystemPrompt.text)
    }

    @Test func slashInvocationBuildsTheSkillMessage() async throws {
        let store = makeStore()
        try store.install(files: md("greet"), sourceFilename: nil)
        let mock = MockProvider(steps: [MockProvider.answer("ok")])
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-sk-\(UUID().uuidString)")!),
                           browser: BrowserEngine(dataStore: .nonPersistent()), skills: store)
        app.providerResolver = { mock }
        app.runSkill("greet", arguments: "Ada")
        await app.session.waitUntilFinished()
        #expect(mock.requests.first?.conversation.messages.first?.text == "<skill name=\"greet\">\nStep 1.\n</skill>\n\nArguments: Ada")
        #expect(app.session.activeSkill?.name == "greet")
    }

    @Test func exampleSkillsParseAndInstall() throws {
        let store = makeStore()
        #expect(ExampleSkills.all.count == 3)
        for example in ExampleSkills.all {
            let parsed = try SkillParser.parse(example.markdown)
            #expect(parsed.name == example.name)
            let installed = try store.installExample(example)
            #expect(installed.name == example.name)
            #expect(installed.enabled)
        }
        #expect(store.skills.count == ExampleSkills.all.count)
    }
}
