#if DEBUG
import SwiftUI
#if os(macOS)
import AppKit
#endif

// Launch arguments set by AppStoreScreenshots and capture*.sh; debug builds only.
enum ScreenshotMode {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "ScreenshotMode") }
    static var stage: String? { UserDefaults.standard.string(forKey: "ScreenshotStage") }
    static var colorScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "ScreenshotAppearance") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}

extension View {
    func screenshotAppearance() -> some View {
        preferredColorScheme(ScreenshotMode.colorScheme)
    }
}

/// Stages one App Store shot with `-ScreenshotStage <name>`: a generated page from a fictional
/// site, and Oak's real agent loop driven by a scripted model.
@MainActor
enum ScreenshotStage {
    #if ATELIER_SCREENSHOTS
    static func makeApp() -> AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let settings = SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                     keychain: KeychainStore(service: "example.screenshots.oak"))
        let model = AppModel(settings: settings, skills: SkillStore(root: root.appending(path: "Skills")),
                             history: TaskHistoryStore(root: root.appending(path: "History")))
        model.providerResolver = { nil }
        return model
    }
    #endif

    static func stageIfRequested(app: AppModel) {
        guard let name = ScreenshotMode.stage else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            #if os(macOS)
            sizeWindow()
            #endif
            await stage(name.split(separator: "-", maxSplits: 1).last.map(String.init) ?? name, app)
            #if ATELIER_SCREENSHOTS && os(macOS)
            ScreenshotWindow.staged(app)
            #endif
        }
    }

    private static var isJapanese: Bool { Locale.preferredLanguages.first?.hasPrefix("ja") ?? false }
    private static func t(_ en: String, _ ja: String) -> String { isJapanese ? ja : en }

    private static func stage(_ name: String, _ app: AppModel) async {
        switch name {
        case "browsing":
            await load(ScreenshotPages.groceries(isJapanese), "https://store.odyssey.example/pasta", app)
            run(app, prompt: t("Add what I need for tomato pasta for two to my cart", "2人分のトマトパスタの材料をカートに入れて"),
                steps: Array(repeating: MockProvider.tool("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 60]), count: 5))
            await waitForFirstStep(app)
            app.session.setStatusForScreenshot(t("Adding fresh basil to the cart", "バジルをカートに追加中"))
        case "answer":
            await load(ScreenshotPages.ferry(isJapanese), "https://ferry.odyssey.example/timetable", app)
            run(app, prompt: t("When's the last ferry from Odyssey Port to Kivotos Central on Saturday?", "土曜、オデュッセイア港からキヴォトス中央への最終便は何時？"), steps: [
                MockProvider.tool("read_text"),
                MockProvider.answer(t(
                    "The last ferry from Odyssey Port on Saturday leaves at **21:40** and reaches Kivotos Central Pier at 22:25. The one before it is at 20:10. An adult ticket is $14.",
                    "土曜のオデュッセイア港発の最終便は **21:40** で、キヴォトス中央桟橋に22:25に着きます。ひとつ前の便は20:10発です。大人の運賃は1,400円です。")),
            ])
        case "steps":
            await load(ScreenshotPages.hotels(isJapanese), "https://kivotos-stays.example/odyssey", app)
            let prompt = t("Compare hotels near Odyssey Harbor for Dec 18–20 with breakfast, under $200 a night",
                           "12月18〜20日、オデュッセイア港の近くで朝食付き1泊2万円以下のホテルを比べて")
            run(app, prompt: prompt,
                steps: Array(repeating: MockProvider.tool("wait_for", ["condition": ["selector_exists": "#never"], "timeout_s": 60]), count: 5))
            await waitForFirstStep(app)
            stageSteps(app, prompt: prompt)
            app.session.setStatusForScreenshot(t("Comparing 4 hotels", "4軒のホテルを比較中"))
        case "result-page":
            await load(ScreenshotPages.hotels(isJapanese), "https://kivotos-stays.example/odyssey", app)
            run(app, prompt: t("Compare hotels near Odyssey Harbor for Dec 18–20 with breakfast, under $200 a night",
                               "12月18〜20日、オデュッセイア港の近くで朝食付き1泊2万円以下のホテルを比べて"), steps: [
                MockProvider.tool("read_text"),
                MockProvider.tool("present_result_page", ["title": .string(t("Odyssey Harbor stays with breakfast", "オデュッセイア港の朝食付きの宿")),
                                                          "markdown": .string(resultMarkdown)]),
                MockProvider.answer(t("Here are 4 hotels with breakfast for Dec 18–20.", "12月18〜20日に泊まれる朝食付きの4軒をまとめました。")),
            ])
            await app.session.waitUntilFinished()
            try? await Task.sleep(for: .seconds(0.5))
            app.session.finalAnswer = nil
        case "handoff":
            await load(ScreenshotPages.signIn(isJapanese), "https://kivotos-stays.example/sign-in", app)
            run(app, prompt: t("Book the Lighthouse Inn for Dec 18–20", "灯台インを12月18〜20日で予約して"), steps: [
                MockProvider.tool("request_user_action", [
                    "reason": .string(t("Sign in with your passkey to book the room", "予約のため、パスキーでサインインしてください")),
                    "until": ["selector_exists": "#signed-in"], "timeout_s": 900,
                ]),
            ])
        case "confirm":
            await load(ScreenshotPages.checkout(isJapanese), "https://store.odyssey.example/checkout", app)
            run(app, prompt: t("Check out and pick the earliest Saturday delivery", "土曜のいちばん早い配達で注文して"), steps: [
                MockProvider.tool("confirm_action", ["summary": .string(t(
                    "Place the order for 7 items, $31.40, delivered Saturday between 10:00 and 12:00.",
                    "7点・合計3,280円を注文し、土曜10:00〜12:00に配達してもらいます。"))]),
            ])
        case "routines":
            installSkills(app)
            await load(ScreenshotPages.ferry(isJapanese), "https://ferry.odyssey.example/timetable", app)
            app.presentedSheet = .skills
        case "skills":
            installSkills(app)
            await load(ScreenshotPages.groceries(isJapanese, cartCount: 0), "https://store.odyssey.example/pasta", app)
            try? await Task.sleep(for: .seconds(0.5))
            #if ATELIER_SCREENSHOTS && os(iOS)
            if UIDevice.current.userInterfaceIdiom == .pad {
                app.presentedSheet = .skills
                return
            }
            #endif
            app.focusPrompt(prefill: "/")
        default:
            break
        }
    }

    /// The status line is the latest step's until a tool runs; replace it after that.
    private static func waitForFirstStep(_ app: AppModel) async {
        for _ in 0..<50 {
            if app.session.transcript.steps.contains(where: { if case .toolCall = $0.kind { true } else { false } }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private static func load(_ html: String, _ url: String, _ app: AppModel) async {
        try? await app.browser.loadHTML(html, baseURL: URL(string: url))
    }

    private static func run(_ app: AppModel, prompt: String, steps: [MockProvider.Step]) {
        let mock = MockProvider(name: "screenshots", id: .apple, steps: steps)
        app.providerResolver = { mock }
        app.session.start(prompt: prompt)
    }

    /// The steps of a hotel search, at the status bar's 9:41.
    private static func stageSteps(_ app: AppModel, prompt: String) {
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 9, minute: 39))!
        let t = app.session.transcript
        t.clear()
        let steps: [TranscriptStep.Kind] = [
            .userPrompt(prompt),
            .thought(self.t("I'll search Kivotos Stays for Odyssey Harbor with the dates filled in.", "キヴォトス・ステイでオデュッセイア港と日付を入れて検索します。")),
            .toolCall(name: "type", input: #"{"ref":"e14","text":"Odyssey Harbor"}"#, result: self.t("Entered Odyssey Harbor", "目的地にオデュッセイア港を入力"), isError: false),
            .toolCall(name: "select_option", input: #"{"option":"2 guests","ref":"e19"}"#, result: self.t("Selected 2 guests", "宿泊人数を2人に設定"), isError: false),
            .toolCall(name: "click", input: #"{"ref":"e23"}"#, result: self.t("Found 24 stays", "24軒の宿が見つかりました"), isError: false),
            .thought(self.t("Filtering to stays with breakfast included.", "朝食付きのプランに絞り込みます。")),
            .toolCall(name: "click", input: #"{"ref":"e41"}"#, result: self.t("Breakfast included · 9 stays", "朝食付きの宿は9軒"), isError: false),
            .toolCall(name: "read_text", input: "", result: self.t("Lighthouse Inn · Odyssey Marina Hotel · Seawall Terrace", "灯台イン・オデュッセイア港ホテル・防波堤テラス"), isError: false),
        ]
        app.session.setScreenshotStepCount(steps.filter { if case .toolCall = $0 { true } else { false } }.count)
        for (i, kind) in steps.enumerated() {
            t.append(TranscriptStep(kind, provider: i == 0 ? nil : .apple, date: base.addingTimeInterval(Double(i) * 12)))
        }
    }

    private static var resultMarkdown: String {
        t("""
        Four stays near Odyssey Harbor have breakfast included for **Dec 18–20** under $200 a night.

        | Hotel | Night | Walk |
        | :--- | ---: | ---: |
        | **Lighthouse Inn** | $148 | 6 min |
        | **Odyssey Marina Hotel** | $182 | 9 min |
        | **Seawall Terrace** | $164 | 12 min |
        | **Dockside Comfort** | $129 | 2 min |

        ## Best picks

        - **Best value:** Lighthouse Inn, with a harbor-view breakfast and free cancellation until Dec 15
        - **Best views:** Odyssey Marina Hotel, with ocean-view rooms on the upper floors
        - **Closest to the ferries:** Dockside Comfort, two minutes from Odyssey Port
        """, """
        オデュッセイア港の近くで、**12月18〜20日**に朝食付き・1泊2万円以下で泊まれるのは4軒です。

        | ホテル | 1泊（円） | 港から |
        | :--- | ---: | ---: |
        | **灯台イン** | 16,800 | 6分 |
        | **オデュッセイア・マリーナホテル** | 19,500 | 9分 |
        | **防波堤テラス** | 17,900 | 12分 |
        | **ドックサイド・コンフォート** | 13,200 | 2分 |

        ## おすすめ

        - **コスパ重視：** 灯台イン。港を眺める朝食付きで、12月15日まで無料キャンセル
        - **眺め重視：** オデュッセイア・マリーナホテル。上層階は海に面した客室
        - **港近重視：** ドックサイド・コンフォート。オデュッセイア港から徒歩2分
        """)
    }

    private static func installSkills(_ app: AppModel) {
        let skills: [(String, String, String?)] = [
            ("weekly-groceries", t("Reorder the usual from the Odyssey School Store", "オデュッセイア購買部でいつもの食材を注文"), nil),
            ("ferry-times", t("Check today's ferries from Odyssey Port", "オデュッセイア港発の今日の連絡船を調べる"), nil),
            ("hotel-compare", t("Compare hotels with breakfast for a city and dates", "都市と日付を指定して朝食付きのホテルを比較"), "<city> <dates>"),
            ("track-parcel", t("Find where a parcel is from its tracking number", "追跡番号から荷物の場所を調べる"), "<tracking number>"),
            ("summarize", t("Summarize the open page in five points", "開いているページを5つのポイントに要約"), nil),
        ]
        let ferry = t(
            """
            Check the Saturday timetable from Odyssey Port to Kivotos Central.

            1. Find the last two ferries after the club meeting.
            2. List departure times and fares side by side.
            3. Flag any change of pier for the robotics team.
            """,
            """
            オデュッセイア港からキヴォトス中央へ向かう土曜日の時刻表を確認します。

            1. 部活のあとに乗れる最終便と、そのひとつ前の便を探します。
            2. 出発時刻と運賃を並べて表示します。
            3. 桟橋が変わる場合はロボット部に伝えるためのメモを添えます。
            """
        )
        for (name, description, hint) in skills {
            let md = """
            ---
            name: \(name)
            description: \(description)
            \(hint.map { "arguments: \"\($0)\"" } ?? "")
            ---
            \(name == "ferry-times" ? ferry : description)
            """
            _ = try? app.skills.install(files: ["SKILL.md": Data(md.utf8)], sourceFilename: "\(name).md", mode: .replace)
        }
    }

    #if os(macOS)
    // Fits the VM's 1502 × 882 pt display; compose.swift scales it onto the 2880 × 1800 canvas.
    private static func sizeWindow(attempt: Int = 0) {
        guard let window = NSApp.windows.first(where: { $0.styleMask.contains(.titled) }) else {
            if attempt < 40 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { sizeWindow(attempt: attempt + 1) } }
            return
        }
        // Applied again after SwiftUI's own restore settles.
        if attempt < 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sizeWindow(attempt: 3) } }
        let size = NSSize(width: 1280, height: 800)
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            window.setFrame(NSRect(origin: NSPoint(x: visible.minX + 20, y: visible.maxY - size.height - 20), size: size),
                            display: true)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
    #endif
}
#endif
