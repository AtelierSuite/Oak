import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct PageContextTests {
    func makeApp(_ provider: MockProvider) -> AppModel {
        let defaults = UserDefaults(suiteName: "oak-ctx-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        settings.historyRetention = .off
        let app = AppModel(
            settings: settings,
            browser: TestBrowser.make(),
            skills: SkillStore(root: FileManager.default.temporaryDirectory.appending(path: "ctx-skills-\(UUID().uuidString)")),
            history: TaskHistoryStore(root: FileManager.default.temporaryDirectory.appending(path: "ctx-hist-\(UUID().uuidString)"))
        )
        app.providerResolver = { provider }
        return app
    }

    @Test func prependsCurrentURLTitleAndSelectedTextToFirstUserMessage() async throws {
        let mock = MockProvider(steps: [MockProvider.answer("Summarized.")])
        let app = makeApp(mock)
        let html = """
        <!doctype html><html><head><title>Article Title</title></head>
        <body><p id="p">The quick brown fox jumps over the lazy dog.</p></body></html>
        """
        try await app.browser.loadHTML(html, baseURL: URL(string: "https://news.example.com/story"))
        _ = try await app.browser.bridge.evaluate("""
            const range = document.createRange();
            range.selectNodeContents(document.getElementById('p'));
            const sel = window.getSelection();
            sel.removeAllRanges();
            sel.addRange(range);
            return sel.toString();
            """)

        app.session.start(prompt: "What does this paragraph mean?")
        await app.session.waitUntilFinished()

        let request = try #require(mock.requests.first)
        #expect(!request.system.contains("news.example.com"), "page context stays out of the cached system prompt")
        let firstMessage = try #require(request.conversation.messages.first)
        #expect(firstMessage.role == .user)
        #expect(firstMessage.text.contains("<page_content source=\"https://news.example.com/story\">"))
        #expect(firstMessage.text.contains("URL: https://news.example.com/story"))
        #expect(firstMessage.text.contains("Title: Article Title"))
        #expect(firstMessage.text.contains("Selected text:\nThe quick brown fox jumps over the lazy dog."))
        #expect(firstMessage.text.hasSuffix("What does this paragraph mean?"))
    }

    @Test func skipsPageContextOnWelcomePage() async throws {
        let mock = MockProvider(steps: [MockProvider.answer("Hi.")])
        let app = makeApp(mock)
        try await app.browser.loadHTML("<title>Oak</title><h1>Welcome</h1>", baseURL: BrowserEngine.welcomeURL)

        app.session.start(prompt: "Find flights")
        await app.session.waitUntilFinished()

        let firstMessage = try #require(mock.requests.first?.conversation.messages.first)
        #expect(firstMessage.text == "Find flights")
        #expect(!firstMessage.text.contains("<page_content"))
    }

    @Test func redactsTokensAndCapsLongSelection() {
        let redactor = Redactor()
        redactor.add(secret: Array("SuperSecret99".utf8))
        let longText = "Secret SuperSecret99 token Bearer abcdefgh123456 " + String(repeating: "a", count: 3000)
        let block = AgentSession.pageContextBlock(
            url: "https://example.com/page",
            title: "My Page",
            selectedText: longText,
            redactor: redactor
        )
        #expect(block.contains("<page_content"))
        #expect(!block.contains("SuperSecret99"))
        #expect(block.contains(Redactor.marker))
        #expect(!block.contains("abcdefgh123456"))
        #expect(block.contains("[REDACTED TOKEN]"))
        #expect(block.count < 2600)
    }

    @Test func selectionSkipsPasswordFields() async throws {
        let browser = TestBrowser.make()
        try await browser.loadHTML("<input id='pw' type='password' value='my-pass-123'>", baseURL: URL(string: "https://auth.example.com"))
        _ = try await browser.bridge.evaluate("""
            const el = document.getElementById('pw');
            el.focus();
            el.setSelectionRange(0, el.value.length);
            return true;
            """)
        let selected = await browser.observer.selectedText()
        #expect(selected == nil)
    }
}
