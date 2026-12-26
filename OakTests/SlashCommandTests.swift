import Foundation
import Testing
@testable import Oak

struct SlashCommandParserTests {
    let skills: Set<String> = ["order-groceries", "hello-oak"]

    @Test func parsesCommands() {
        #expect(SlashCommandParser.parse("/order-groceries milk, eggs", skillNames: skills) == .skill(name: "order-groceries", arguments: "milk, eggs"))
        #expect(SlashCommandParser.parse("/hello-oak", skillNames: skills) == .skill(name: "hello-oak", arguments: ""))
        #expect(SlashCommandParser.parse("/claude find flights", skillNames: skills) == .unknown(name: "claude"))
        #expect(SlashCommandParser.parse("/stop", skillNames: skills) == .builtin(.stop, arguments: ""))
        #expect(SlashCommandParser.parse("/nope do it", skillNames: skills) == .unknown(name: "nope"))
    }

    @Test func onlyALeadingSlashCounts() {
        #expect(SlashCommandParser.parse("compare a/b testing", skillNames: skills) == .plain("compare a/b testing"))
        #expect(SlashCommandParser.parse("  plain text ", skillNames: skills) == .plain("plain text"))
        #expect(SlashCommandParser.parse("/", skillNames: skills) == .plain("/"))
        #expect(SlashCommandParser.parse("/usr/bin is a path", skillNames: skills) == .plain("/usr/bin is a path"))
    }

    @Test func partialAndFuzzy() {
        #expect(SlashCommandParser.partialCommand("/ord") == "ord")
        #expect(SlashCommandParser.partialCommand("/ord x") == nil)
        #expect(SlashCommandParser.fuzzyScore("ord", in: "order-groceries") == 0)
        #expect(SlashCommandParser.fuzzyScore("ogr", in: "order-groceries") != nil)
        #expect(SlashCommandParser.fuzzyScore("xyz", in: "order-groceries") == nil)
    }
}

@MainActor
struct PromptRoutingTests {
    func makeApp() throws -> (AppModel, MockProvider) {
        let store = SkillStore(root: FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)"))
        try store.install(files: ["SKILL.md": Data("---\nname: greet\ndescription: Say hi\n---\nGreet.".utf8)], sourceFilename: nil)
        let mock = MockProvider(steps: [MockProvider.answer("ok")])
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-p-\(UUID().uuidString)")!),
                           browser: BrowserEngine(dataStore: .nonPersistent()), skills: store)
        app.providerResolver = { mock }
        return (app, mock)
    }

    @Test func suggestionsChipAndSubmit() async throws {
        let (app, mock) = try makeApp()
        app.promptText = "/gr"
        #expect(app.slashSuggestions.map(\.name).first == "greet")
        app.chooseSuggestion(app.slashSuggestions[0])
        #expect(app.selectedCommand == "greet")
        app.promptText = "Ada"
        app.submitPrompt()
        await app.session.waitUntilFinished()
        #expect(mock.requests.first?.conversation.messages.first?.text.hasSuffix("Arguments: Ada") == true)
        #expect(app.selectedCommand == nil)
    }

    @Test func suggestionsStopAtTheRowsShown() throws {
        let (app, _) = try makeApp()
        for i in 0..<8 {
            try app.skills.install(files: ["SKILL.md": Data("---\nname: skill-\(i)\ndescription: d\n---\n".utf8)], sourceFilename: nil)
        }
        app.promptText = "/"
        #expect(app.slashSuggestions.count == AppModel.maxSuggestions)
    }

    @Test func typingTheFullCommandMakesAChip() throws {
        let (app, _) = try makeApp()
        app.promptText = "/greet "
        #expect(app.selectedCommand == "greet")
        #expect(app.promptText == "")
    }

    @Test func disabledSkillsLeaveAutocompleteAndUnknownShowsAnError() throws {
        let (app, _) = try makeApp()
        app.skills.setEnabled("greet", false)
        app.promptText = "/gr"
        #expect(!app.slashSuggestions.map(\.name).contains("greet"))
        app.promptText = "/greet now"
        app.submitPrompt()
        #expect(app.promptError == "No skill named greet.")
        #expect(!app.session.isRunning)
    }
}
