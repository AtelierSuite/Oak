import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct TaskHistoryTests {
    func makeTempDir(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func savesFinishedTasksToDiskAndReloads() async throws {
        let dir = makeTempDir("oak-history")
        let defaults = UserDefaults(suiteName: "oak-hist-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let store = TaskHistoryStore(root: dir)
        let app = AppModel(settings: settings, browser: TestBrowser.make(),
                           skills: SkillStore(root: makeTempDir("oak-skills")), history: store)
        let mock = MockProvider(name: "test-model", steps: [
            MockProvider.tool("read_text"),
            MockProvider.answer("The store is closed on Sunday."),
        ])
        app.providerResolver = { mock }
        try await app.browser.loadHTML("<title>Hours</title><p>Closed Sunday</p>", baseURL: URL(string: "https://shop.example.com/hours"))

        app.session.start(prompt: "Is the store open Sunday?")
        await app.session.waitUntilFinished()

        #expect(store.records.count == 1)
        let saved = try #require(store.records.first)
        #expect(saved.prompt == "Is the store open Sunday?")
        #expect(saved.succeeded)
        #expect(saved.finalAnswer == "The store is closed on Sunday.")
        #expect(saved.visitedHosts == ["shop.example.com"])
        #expect(saved.modelName == "test-model")
        #expect(!saved.steps.isEmpty)

        // Reload from disk to verify persistence across launches.
        let reloaded = TaskHistoryStore(root: dir)
        #expect(reloaded.records.count == 1)
        let loaded = try #require(reloaded.records.first)
        #expect(loaded.id == saved.id)
        #expect(loaded.prompt == saved.prompt)
        #expect(loaded.succeeded == saved.succeeded)
        #expect(loaded.finalAnswer == saved.finalAnswer)
        #expect(loaded.visitedHosts == saved.visitedHosts)
        #expect(loaded.modelName == saved.modelName)
        #expect(loaded.steps.map(\.kind) == saved.steps.map(\.kind))
        #expect(reloaded.filtered(query: "Sunday").count == 1)
        #expect(reloaded.filtered(query: "shop.example.com").count == 1)
        #expect(reloaded.filtered(query: "nonexistent").isEmpty)
    }

    @Test func secretsNeverReachSavedHistoryOnDisk() async throws {
        let dir = makeTempDir("oak-history-secret")
        let defaults = UserDefaults(suiteName: "oak-hist-sec-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let store = TaskHistoryStore(root: dir)
        let app = AppModel(settings: settings, browser: TestBrowser.make(),
                           skills: SkillStore(root: makeTempDir("oak-skills-sec")), history: store)

        let secretValue = "TopSecret-Hunter42!"
        let mock = MockProvider(steps: [
            MockProvider.tool("snapshot", ["mode": "full"]),
            MockProvider.dynamic { conv in
                let snap = MockProvider.lastToolResultText(conv)
                let pw = MockProvider.ref(in: snap, role: "textbox", name: "Password") ?? "e1"
                let btn = MockProvider.ref(in: snap, role: "button", name: "Sign in") ?? "e2"
                return [.toolCall(ToolCall(id: "s1", name: "request_secret", input: [
                    "label": "Password", "kind": "password", "ref": .string(pw), "submit_ref": .string(btn),
                ])), .turnEnded(.toolUse)]
            },
            MockProvider.tool("snapshot", ["mode": "compact"]),
            MockProvider.answer("Signed in with \(secretValue) and Bearer abcdefgh99999999."),
        ])
        app.providerResolver = { mock }
        try await app.browser.loadHTML(
            "<form onsubmit='event.preventDefault()'><label>Password <input type='password'></label><button>Sign in</button></form>",
            baseURL: URL(string: "https://login.example.com")
        )

        app.session.start(prompt: "Sign me in")
        for _ in 0..<100 where app.secrets.pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        app.secrets.answer(secretValue)
        await app.session.waitUntilFinished()

        let fileURL = dir.appending(path: "history.json")
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!raw.contains(secretValue), "secret value must never be stored on disk")
        #expect(!raw.contains("abcdefgh99999999"), "token must be redacted from history")
        #expect(raw.contains(Redactor.marker))
    }

    @Test func retentionSettingControlsRecordingAndPruning() {
        let dir = makeTempDir("oak-history-ret")
        let store = TaskHistoryStore(root: dir)
        let now = Date()
        let old = TaskRecord(prompt: "Old task", startedAt: now.addingTimeInterval(-15 * 86_400),
                             finishedAt: now.addingTimeInterval(-15 * 86_400), succeeded: true, finalAnswer: "Old", steps: [])
        let recent = TaskRecord(prompt: "Recent task", startedAt: now.addingTimeInterval(-2 * 86_400),
                                finishedAt: now.addingTimeInterval(-2 * 86_400), succeeded: true, finalAnswer: "Recent", steps: [])

        store.record(old, retention: .off, now: now)
        #expect(store.records.isEmpty)

        store.record(old, retention: .thirtyDays, now: now)
        store.record(recent, retention: .thirtyDays, now: now)
        #expect(store.records.count == 2)

        store.prune(retention: .sevenDays, now: now)
        #expect(store.records.map(\.prompt) == ["Recent task"])

        store.delete(id: recent.id)
        #expect(store.records.isEmpty)
    }

    @Test func saveAsSkillDraftProducesValidInstallableSkill() throws {
        let record = TaskRecord(
            prompt: "Compare hotel prices near Odyssey Harbor",
            startedAt: .now,
            finishedAt: .now,
            succeeded: true,
            finalAnswer: "Compared 4 hotels.",
            steps: [
                TranscriptStep(.toolCall(name: "navigate", input: #"{"url":"https://hotels.example.com"}"#, result: "Loaded", isError: false)),
                TranscriptStep(.toolCall(name: "type", input: #"{"ref":"e1","text":"Odyssey Harbor","submit":true}"#, result: "Typed", isError: false)),
                TranscriptStep(.toolCall(name: "click", input: #"{"ref":"e2"}"#, result: "Error", isError: true)),
                TranscriptStep(.toolCall(name: "extract", input: #"{"kind":"list"}"#, result: "Rows", isError: false)),
            ],
            visitedHosts: ["hotels.example.com", "maps.example.com"],
            modelName: "claude-opus-5-5",
            stepCount: 4
        )

        let draft = SkillDraft.from(record: record, existingNames: ["compare-hotel-prices-near-odyssey-harbor"])
        #expect(draft.name == "compare-hotel-prices-near-odyssey-harbor-2")
        #expect(draft.allowedDomains == ["hotels.example.com", "maps.example.com"])
        #expect(draft.body.contains("https://hotels.example.com"))
        #expect(draft.body.contains("Odyssey Harbor"))
        #expect(!draft.body.contains("Error"))

        let markdown = draft.renderMarkdown()
        let parsed = try SkillParser.parse(markdown)
        #expect(parsed.name == draft.name)
        #expect(parsed.allowedDomains == ["hotels.example.com", "maps.example.com"])

        let skills = SkillStore(root: makeTempDir("oak-draft-skills"))
        let installed = try skills.install(files: ["SKILL.md": Data(markdown.utf8)], sourceFilename: nil)
        #expect(installed.name == draft.name)
    }

    @Test func rerunStartsTaskAgain() async throws {
        let dir = makeTempDir("oak-rerun")
        let defaults = UserDefaults(suiteName: "oak-rerun-\(UUID().uuidString)")!
        let app = AppModel(settings: SettingsStore(defaults: defaults), browser: TestBrowser.make(),
                           skills: SkillStore(root: makeTempDir("oak-rerun-skills")),
                           history: TaskHistoryStore(root: dir))
        let mock = MockProvider(steps: [MockProvider.answer("Re-ran successfully.")])
        app.providerResolver = { mock }
        let record = TaskRecord(prompt: "Check the weather", startedAt: .now, succeeded: true, finalAnswer: "Sunny", steps: [])

        app.rerunTask(record)
        await app.session.waitUntilFinished()

        #expect(app.session.finalAnswer == "Re-ran successfully.")
        #expect(app.history.records.first?.prompt == "Check the weather")
    }
}
