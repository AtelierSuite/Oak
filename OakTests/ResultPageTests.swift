import Foundation
import Testing
@testable import Oak

/// Tests for agent-generated Markdown result pages presented in the WebView once a task finishes.
@MainActor
@Suite(.serialized)
struct ResultPageTests {
    private func makeApp(_ provider: MockProvider) -> AppModel {
        let defaults = UserDefaults(suiteName: "oak-result-tests-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        let app = AppModel(settings: settings, browser: TestBrowser.make())
        app.providerResolver = { provider }
        return app
    }

    @Test func markdownRendererFormatsRichContentAndBlocksXSS() {
        let md = """
        # Summary

        Here is **bold**, *italic*, ~~old~~, and `code`.
        Visit [Apple](https://apple.com) or [bad](javascript:alert(1)).
        <script>window.pwned = true;</script>

        ## Versions

        | App | Latest | Previous |
        | :--- | :---: | ---: |
        | Atelier Tables | 2.4.0 | 2.3.1 |

        > A note
        """
        let html = ResultPageRenderer.renderHTML(for: ResultPage(title: "Test <Title>", markdown: md, prompt: "Prompt"))
        #expect(html.contains("<title>Test &lt;Title&gt;</title>"))
        #expect(html.contains("<h1>Summary</h1>"))
        #expect(html.contains("<strong>bold</strong>"))
        #expect(html.contains("<em>italic</em>"))
        #expect(html.contains("<del>old</del>"))
        #expect(html.contains("<code>code</code>"))
        #expect(html.contains("<a href=\"https://apple.com\">Apple</a>"))
        #expect(!html.contains("javascript:alert"))
        #expect(!html.contains("<script>window.pwned"))
        #expect(html.contains("&lt;script&gt;window.pwned = true;&lt;/script&gt;"))
        #expect(html.contains("<table>"))
        #expect(html.contains("<th style=\"text-align:center\">Latest</th>"))
        #expect(html.contains("<td style=\"text-align:left\">Atelier Tables</td>"))
        #expect(html.contains("<blockquote>"))
    }

    @Test func orderedListsKeepTheirNumbers() {
        #expect(ResultPageRenderer.markdownToHTML("1. First\n\n2. Second\n\n3. Third")
                == "<ol>\n<li>First</li>\n<li>Second</li>\n<li>Third</li>\n</ol>")
        #expect(ResultPageRenderer.markdownToHTML("1. Hotel A\n   - $120\n   - Pool\n2. Hotel B\n   - $90\n\nDone")
                == "<ol>\n<li>Hotel A\n<ul>\n<li>$120</li>\n<li>Pool</li>\n</ul>\n</li>\n<li>Hotel B\n<ul>\n<li>$90</li>\n</ul>\n</li>\n</ol>\n<p>Done</p>")
        #expect(ResultPageRenderer.markdownToHTML("3. Third\nText").hasPrefix("<ol start=\"3\">\n<li>Third</li>"))
    }

    @Test func aSkillsResultPageShowsTheCommandNotItsInstructions() async throws {
        let store = SkillStore(root: FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)"))
        try store.install(files: ["SKILL.md": Data("---\nname: compare\ndescription: d\n---\nCompare prices.".utf8)], sourceFilename: nil)
        let app = AppModel(settings: SettingsStore(defaults: UserDefaults(suiteName: "oak-result-tests-\(UUID().uuidString)")!),
                           browser: TestBrowser.make(), skills: store)
        let mock = MockProvider(steps: [
            MockProvider.tool("present_result_page", ["title": "Mugs", "markdown": "Blue wins."]),
            MockProvider.answer("Done."),
        ])
        app.providerResolver = { mock }
        app.runSkill("compare", arguments: "mugs")
        await app.session.waitUntilFinished()
        #expect(app.browser.lastResultPage?.prompt == "/compare mugs")
    }

    @Test func promptWhatIPadsSupportIPadOS27() async throws {
        let prompt = "What iPads support iPadOS 27?"
        let sourcePage = """
        data:text/html,<title>iPadOS 27 Compatibility</title><main><h1>iPadOS 27</h1>\
        <p>Supported models: iPad Pro (M4 and later), iPad Air (M2 and later), \
        iPad mini (A17 Pro and later), and iPad (A16 and later).</p></main>
        """
        let markdown = """
        ## Supported iPad Models

        iPadOS 27 supports the following iPad models:

        - **iPad Pro**: M4 and later
        - **iPad Air**: M2 and later
        - **iPad mini**: A17 Pro and later
        - **iPad**: A16 and later
        """
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(sourcePage)]),
            MockProvider.tool("read_text"),
            MockProvider.tool("present_result_page", [
                "title": "iPads Supporting iPadOS 27",
                "markdown": .string(markdown),
            ]),
            MockProvider.answer("Shown the supported iPad models for iPadOS 27 on the result page."),
        ])

        let app = makeApp(mock)
        app.session.start(prompt: prompt)
        await app.session.waitUntilFinished()

        let page = try #require(app.browser.lastResultPage)
        #expect(page.title == "iPads Supporting iPadOS 27")
        #expect(page.prompt == prompt)
        #expect(app.browser.title == "iPads Supporting iPadOS 27")

        let heading = try await app.browser.bridge.evaluate("return document.querySelector('article h2')?.textContent;")
        #expect(heading == "Supported iPad Models")
        let itemCount = try await app.browser.bridge.evaluate("return document.querySelectorAll('article ul li').length;")
        #expect(itemCount == 4)
        let promptText = try await app.browser.bridge.evaluate("return document.querySelector('.oak-prompt')?.textContent;")
        #expect(promptText.stringValue == prompt)
        let bodyText = try await app.browser.bridge.evaluate("return document.body.innerText;").stringValue ?? ""
        #expect(bodyText.contains("iPad Pro"))
        #expect(bodyText.contains("iPad mini"))
    }

    @Test func promptGatherTop5HeadlinesOnHackerNews() async throws {
        let prompt = "Gather the top 5 headlines on Hacker News"
        let hnPage = """
        data:text/html,<title>Hacker News</title><main><ol>\
        <li><a href="https://example.com/1">Show HN: Oak Agentic Browser</a></li>\
        <li><a href="https://example.com/2">Swift 6 Concurrency Deep Dive</a></li>\
        <li><a href="https://example.com/3">WebKit Performance Improvements</a></li>\
        <li><a href="https://example.com/4">Designing Fast Local-First Apps</a></li>\
        <li><a href="https://example.com/5">SQLite Query Planner Internals</a></li>\
        <li><a href="https://example.com/6">Sixth Story Not Included</a></li>\
        </ol></main>
        """
        let markdown = """
        Here are the top 5 stories currently on Hacker News:

        1. [Show HN: Oak Agentic Browser](https://example.com/1)
        2. [Swift 6 Concurrency Deep Dive](https://example.com/2)
        3. [WebKit Performance Improvements](https://example.com/3)
        4. [Designing Fast Local-First Apps](https://example.com/4)
        5. [SQLite Query Planner Internals](https://example.com/5)
        """
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(hnPage)]),
            MockProvider.tool("present_result_page", [
                "title": "Top 5 Hacker News Headlines",
                "markdown": .string(markdown),
            ]),
            MockProvider.answer("Gathered the top 5 Hacker News headlines on the result page."),
        ])

        let app = makeApp(mock)
        app.session.start(prompt: prompt)
        await app.session.waitUntilFinished()

        let page = try #require(app.browser.lastResultPage)
        #expect(page.title == "Top 5 Hacker News Headlines")
        #expect(page.prompt == prompt)

        let links = try await app.browser.bridge.evaluate("""
            return Array.from(document.querySelectorAll('article ol li a')).map(a => ({
                text: a.textContent,
                href: a.getAttribute('href')
            }));
            """).arrayValue ?? []
        #expect(links.count == 5)
        #expect(links[0]["text"] == "Show HN: Oak Agentic Browser")
        #expect(links[0]["href"] == "https://example.com/1")
        #expect(links[4]["text"] == "SQLite Query Planner Internals")
        #expect(links[4]["href"] == "https://example.com/5")
    }

    @Test func promptListLast3AtelierTablesLibrettoDazzleVersionsInTable() async throws {
        let prompt = "List last 3 Atelier Tables, Libretto, Dazzle versions in a table"
        let releasesPage = """
        data:text/html,<title>Atelier Releases</title><main>\
        <p>Atelier Tables: 2.4.0, 2.3.1, 2.3.0</p>\
        <p>Libretto: 1.9.2, 1.9.1, 1.9.0</p>\
        <p>Dazzle: 3.2.0, 3.1.4, 3.1.3</p>\
        </main>
        """
        let markdown = """
        | App | Latest | Previous | Third-Latest |
        | :--- | :---: | :---: | :---: |
        | **Atelier Tables** | `2.4.0` | `2.3.1` | `2.3.0` |
        | **Libretto** | `1.9.2` | `1.9.1` | `1.9.0` |
        | **Dazzle** | `3.2.0` | `3.1.4` | `3.1.3` |
        """
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(releasesPage)]),
            MockProvider.tool("read_text"),
            MockProvider.tool("present_result_page", [
                "title": "Latest Atelier App Versions",
                "markdown": .string(markdown),
            ]),
            MockProvider.answer("Listed the last 3 versions of Atelier Tables, Libretto, and Dazzle in a table."),
        ])

        let app = makeApp(mock)
        app.session.start(prompt: prompt)
        await app.session.waitUntilFinished()

        let page = try #require(app.browser.lastResultPage)
        #expect(page.title == "Latest Atelier App Versions")
        #expect(page.prompt == prompt)

        let headers = try await app.browser.bridge.evaluate(
            "return Array.from(document.querySelectorAll('article table thead th')).map(th => th.textContent);"
        ).arrayValue?.compactMap(\.stringValue) ?? []
        #expect(headers == ["App", "Latest", "Previous", "Third-Latest"])

        let rows = try await app.browser.bridge.evaluate("""
            return Array.from(document.querySelectorAll('article table tbody tr')).map(tr =>
                Array.from(tr.querySelectorAll('td')).map(td => td.textContent)
            );
            """).arrayValue ?? []
        #expect(rows.count == 3)
        #expect(rows[0].arrayValue?.compactMap(\.stringValue) == ["Atelier Tables", "2.4.0", "2.3.1", "2.3.0"])
        #expect(rows[1].arrayValue?.compactMap(\.stringValue) == ["Libretto", "1.9.2", "1.9.1", "1.9.0"])
        #expect(rows[2].arrayValue?.compactMap(\.stringValue) == ["Dazzle", "3.2.0", "3.1.4", "3.1.3"])
    }

    @Test func actionPromptStaysOnSiteWithoutResultPage() async throws {
        let mock = MockProvider(steps: [
            MockProvider.tool("navigate", ["url": .string(AgentSessionTests.subscribePage)]),
            MockProvider.answer("Stayed on the newsletter page."),
        ])
        let app = makeApp(mock)
        app.session.start(prompt: "Open the newsletter page")
        await app.session.waitUntilFinished()

        #expect(app.browser.lastResultPage == nil)
        #expect(app.browser.title == "News")
    }
}
