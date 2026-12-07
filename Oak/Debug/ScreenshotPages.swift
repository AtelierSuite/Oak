#if DEBUG
import Foundation

/// Pages from fictional sites for the App Store screenshots, in English or Japanese.
nonisolated enum ScreenshotPages {
    private static func page(_ ja: Bool, title: String, brand: String, color: String, nav: [String], cart: Int? = nil, body: String) -> String {
        let cartBadge = cart.map { #"<span class="cart">\#(ja ? "カート" : "Cart") <b>\#($0)</b></span>"# } ?? ""
        return """
        <!doctype html><html lang="\(ja ? "ja" : "en")"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>\(title)</title>
        <style>
        :root { --brand: \(color); }
        * { box-sizing: border-box; }
        body { margin: 0; font-family: -apple-system, system-ui, "Hiragino Sans", sans-serif; color: #1c211d; background: #f6f5f1; -webkit-text-size-adjust: 100%; }
        header { background: var(--brand); color: white; padding: calc(env(safe-area-inset-top) + 14px) 20px 14px; display: flex; align-items: center; justify-content: space-between; }
        header .brand { font-weight: 800; font-size: 21px; letter-spacing: -0.2px; }
        header .cart { background: rgba(255,255,255,.18); padding: 6px 12px; border-radius: 999px; font-size: 15px; }
        header .cart b { background: white; color: var(--brand); border-radius: 999px; padding: 1px 7px; margin-left: 4px; }
        nav { display: flex; gap: 18px; padding: 10px 20px; background: white; border-bottom: 1px solid #e6e3dc; font-size: 15px; color: #59615a; overflow: hidden; white-space: nowrap; }
        nav span:first-child { color: var(--brand); font-weight: 600; }
        main { padding: 18px 16px 140px; max-width: 980px; margin: 0 auto; }
        h1 { font-size: 25px; margin: 4px 4px 4px; letter-spacing: -0.3px; }
        .sub { color: #6b716b; margin: 0 4px 16px; font-size: 15px; }
        .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(160px, 1fr)); gap: 12px; }
        .card { background: white; border-radius: 16px; padding: 12px; box-shadow: 0 1px 3px rgba(0,0,0,.06); }
        .card svg { width: 100%; height: 96px; display: block; background: #f1efe8; border-radius: 12px; }
        .card .name { font-weight: 600; font-size: 15px; margin: 10px 2px 2px; }
        .card .meta { color: #6b716b; font-size: 13px; margin: 0 2px 10px; }
        .row { display: flex; align-items: center; justify-content: space-between; }
        .price { font-weight: 700; font-size: 16px; }
        .btn { background: var(--brand); color: white; border: 0; border-radius: 999px; padding: 7px 14px; font-size: 14px; font-weight: 600; }
        .btn.done { background: #e7f0e3; color: #2f6b2c; }
        .btn.big { width: 100%; padding: 14px; font-size: 17px; border-radius: 14px; }
        .panel { background: white; border-radius: 18px; padding: 6px 16px; box-shadow: 0 1px 3px rgba(0,0,0,.06); margin-bottom: 14px; }
        .line { display: flex; justify-content: space-between; padding: 12px 0; border-bottom: 1px solid #efece6; font-size: 16px; }
        .line:last-child { border-bottom: 0; }
        .line .muted { color: #6b716b; }
        .total { font-weight: 800; font-size: 19px; }
        table { width: 100%; border-collapse: collapse; font-size: 16px; }
        th { text-align: left; color: #6b716b; font-weight: 600; font-size: 13px; padding: 10px 6px; }
        td { padding: 12px 6px; border-top: 1px solid #efece6; }
        td.time { font-weight: 700; font-variant-numeric: tabular-nums; }
        tr.last td { background: #fff7e0; }
        .tag { display: inline-block; font-size: 12px; font-weight: 700; color: #8a5a00; background: #ffe9b0; border-radius: 6px; padding: 2px 6px; margin-left: 6px; }
        .hotel { display: flex; gap: 12px; background: white; border-radius: 16px; padding: 12px; margin-bottom: 12px; box-shadow: 0 1px 3px rgba(0,0,0,.06); }
        .hotel .pic { flex: 0 0 104px; height: 104px; border-radius: 12px; }
        .hotel .name { font-weight: 700; font-size: 16px; }
        .hotel .meta { color: #6b716b; font-size: 13px; margin: 3px 0 8px; }
        .chip { display: inline-block; font-size: 12px; background: #eaf2ff; color: #1d5bb8; border-radius: 6px; padding: 2px 6px; }
        .filters { display: flex; gap: 8px; margin: 0 0 14px; flex-wrap: wrap; }
        .filters span { background: white; border: 1px solid #e0ddd5; border-radius: 999px; padding: 6px 12px; font-size: 14px; }
        .filters span.on { background: var(--brand); color: white; border-color: var(--brand); }
        .field { border: 1px solid #d9d6ce; border-radius: 12px; padding: 14px; font-size: 16px; color: #8a8f8a; margin: 8px 0 14px; background: white; }
        .center { max-width: 420px; margin: 24px auto; text-align: center; }
        .center h1 { margin-top: 18px; }
        .or { color: #8a8f8a; font-size: 14px; margin: 16px 0; }
        .key { width: 84px; height: 84px; border-radius: 24px; background: var(--brand); margin: 0 auto; display: grid; place-items: center; }
        </style></head><body>
        <header><span class="brand">\(brand)</span>\(cartBadge)</header>
        <nav>\(nav.map { "<span>\($0)</span>" }.joined())</nav>
        <main>\(body)</main>
        </body></html>
        """
    }

    // MARK: Odyssey School Store

    private static let greenleafColor = "#1f6f78"

    private static func greenleafBrand(_ ja: Bool) -> String { ja ? "オデュッセイア購買部" : "Odyssey School Store" }
    private static func greenleafNav(_ ja: Bool) -> [String] {
        ja ? ["パスタ・麺", "野菜", "乳製品", "船内食", "セール"] : ["Pasta", "Produce", "Dairy", "Galley", "Deals"]
    }

    static func groceries(_ ja: Bool, cartCount: Int = 4) -> String {
        let items: [(en: String, ja: String, meta: (String, String), price: (String, String), art: String)] = [
            ("Spaghetti No. 5", "スパゲッティ 1.6mm", ("500 g", "500g"), ("$2.40", "248円"), Art.pasta),
            ("Whole peeled tomatoes", "ホールトマト缶", ("400 g can", "400g"), ("$1.90", "158円"), Art.tomato),
            ("Garlic", "にんにく", ("3 bulbs", "3個入り"), ("$1.60", "198円"), Art.garlic),
            ("Fresh basil", "フレッシュバジル", ("20 g", "20g"), ("$2.20", "198円"), Art.basil),
            ("Parmigiano Reggiano", "パルミジャーノ", ("150 g", "150g"), ("$6.80", "698円"), Art.cheese),
            ("Extra virgin olive oil", "EXVオリーブオイル", ("500 ml", "500ml"), ("$8.90", "898円"), Art.oil),
            ("Yellow onions", "玉ねぎ", ("1 kg bag", "3個入り"), ("$2.10", "198円"), Art.onion),
            ("Free-range eggs", "平飼いたまご", ("6 eggs", "6個入り"), ("$3.50", "298円"), Art.eggs),
        ]
        let cards = items.enumerated().map { i, item in
            let inCart = i < cartCount
            return """
            <div class="card">\(item.art)<div class="name">\(ja ? item.ja : item.en)</div>
            <div class="meta">\(ja ? item.meta.1 : item.meta.0)</div>
            <div class="row"><span class="price">\(ja ? item.price.1 : item.price.0)</span>
            <button class="btn\(inCart ? " done" : "")">\(inCart ? (ja ? "追加済み" : "In cart") : (ja ? "追加" : "Add"))</button></div></div>
            """
        }.joined()
        let body = """
        <h1>\(ja ? "トマトパスタの材料" : "Tomato pasta night")</h1>
        <p class="sub">\(ja ? "2人分のおすすめセット・学生寮と船内へ当日お届け" : "Everything for two, delivered to the dorms and ships today")</p>
        <div class="grid">\(cards)</div>
        """
        return page(ja, title: greenleafBrand(ja), brand: greenleafBrand(ja), color: greenleafColor, nav: greenleafNav(ja),
                    cart: cartCount, body: body)
    }

    static func checkout(_ ja: Bool) -> String {
        let lines: [(String, String, String, String)] = [
            ("Spaghetti No. 5", "スパゲッティ 1.6mm", "$2.40", "248円"),
            ("Whole peeled tomatoes × 2", "ホールトマト缶 × 2", "$3.80", "316円"),
            ("Garlic", "にんにく", "$1.60", "198円"),
            ("Fresh basil", "フレッシュバジル", "$2.20", "198円"),
            ("Parmigiano Reggiano", "パルミジャーノ", "$6.80", "698円"),
            ("Extra virgin olive oil", "EXVオリーブオイル", "$8.90", "898円"),
        ]
        let items = lines.map { #"<div class="line"><span>\#(ja ? $0.1 : $0.0)</span><span>\#(ja ? $0.3 : $0.2)</span></div>"# }.joined()
        let body = """
        <h1>\(ja ? "ご注文内容の確認" : "Review your order")</h1>
        <p class="sub">\(ja ? "7点の商品" : "7 items")</p>
        <div class="panel">\(items)</div>
        <div class="panel">
        <div class="line"><span class="muted">\(ja ? "お届け日時" : "Delivery")</span><span>\(ja ? "土曜 10:00〜12:00・第3学生寮" : "Sat 10:00–12:00 · Dorm 3")</span></div>
        <div class="line"><span class="muted">\(ja ? "配送料" : "Delivery fee")</span><span>\(ja ? "524円" : "$5.70")</span></div>
        <div class="line"><span class="total">\(ja ? "合計" : "Total")</span><span class="total">\(ja ? "3,280円" : "$31.40")</span></div>
        </div>
        <button class="btn big">\(ja ? "注文を確定する" : "Place order")</button>
        """
        return page(ja, title: greenleafBrand(ja), brand: greenleafBrand(ja), color: greenleafColor, nav: greenleafNav(ja),
                    cart: 7, body: body)
    }

    // MARK: Odyssey Ferry Lines

    static func ferry(_ ja: Bool) -> String {
        let times = [("11:20", "12:05"), ("13:50", "14:35"), ("16:00", "16:45"), ("20:10", "20:55"), ("21:40", "22:25")]
        let rows = times.enumerated().map { i, t in
            let last = i == times.count - 1
            return "<tr\(last ? #" class="last""# : "")><td class=\"time\">\(t.0)\(last ? #"<span class="tag">\#(ja ? "最終" : "Last")</span>"# : "")</td><td class=\"time\">\(t.1)</td><td>\(i % 2 == 0 ? (ja ? "なみかぜ号" : "Wavecrest") : (ja ? "かもめ号" : "Seagull"))</td></tr>"
        }.joined()
        let body = """
        <h1>\(ja ? "オデュッセイア港 → キヴォトス中央桟橋" : "Odyssey Port → Kivotos Central Pier")</h1>
        <p class="sub">\(ja ? "土曜・日曜・祝日ダイヤ ・ 大人 1,400円 / 小人 700円" : "Saturday, Sunday and holidays · Adult $14 · Child $7")</p>
        <div class="panel"><table>
        <tr><th>\(ja ? "オデュッセイア港 発" : "Departs")</th><th>\(ja ? "中央桟橋 着" : "Arrives")</th><th>\(ja ? "船名" : "Vessel")</th></tr>
        \(rows)</table></div>
        """
        let brand = ja ? "オデュッセイア連絡船" : "Odyssey Ferry Lines"
        return page(ja, title: brand, brand: brand, color: "#1d4e89",
                    nav: ja ? ["時刻表", "運賃", "運航情報", "アクセス"] : ["Timetable", "Fares", "Service updates", "Getting here"],
                    body: body)
    }

    // MARK: Kivotos Stays

    private static func harborBrand(_ ja: Bool) -> String { ja ? "キヴォトス・ステイ" : "Kivotos Stays" }
    private static let harborColor = "#7a3f8f"

    static func hotels(_ ja: Bool) -> String {
        let hotels: [(String, String, String, String, String, String)] = [
            ("Lighthouse Inn", "灯台イン", "4.6 · 6 min to the ferry pier", "4.6 ・ 連絡船乗り場まで徒歩6分", "$148", "16,800円"),
            ("Odyssey Marina Hotel", "オデュッセイア・マリーナホテル", "4.8 · Ocean views", "4.8 ・ オーシャンビュー", "$182", "19,500円"),
            ("Seawall Terrace", "防波堤テラス", "4.5 · Rooftop deck", "4.5 ・ 屋上デッキ付き", "$164", "17,900円"),
            ("Dockside Comfort", "ドックサイド・コンフォート", "4.2 · 2 min to Odyssey Port", "4.2 ・ オデュッセイア港から徒歩2分", "$129", "13,200円"),
            ("Shipyard Hostel", "造船所ホステル", "4.4 · Near the academy", "4.4 ・ 学園のそば", "$171", "18,400円"),
        ]
        let gradients = ["#c8a27a,#7d5a3c", "#8fb3c9,#3c6a86", "#d9a06b,#8a3f2a", "#a7b0bd,#4f5b6b", "#9fbf8f,#4e6e43"]
        let cards = hotels.enumerated().map { i, h in
            """
            <div class="hotel"><div class="pic" style="background: linear-gradient(160deg, \(gradients[i]))"></div>
            <div><div class="name">\(ja ? h.1 : h.0)</div><div class="meta">\(ja ? h.3 : h.2)</div>
            <span class="chip">\(ja ? "朝食付き" : "Breakfast included")</span>
            <div class="price" style="margin-top:8px">\(ja ? h.5 : h.4)<span class="muted" style="font-weight:400;font-size:13px;color:#6b716b"> \(ja ? "/ 泊" : "/ night")</span></div></div></div>
            """
        }.joined()
        let body = """
        <h1>\(ja ? "オデュッセイア港湾地区の宿 9件" : "9 stays near Odyssey Harbor")</h1>
        <p class="sub">\(ja ? "12月18日〜20日 ・ 2名" : "Dec 18 – 20 · 2 guests")</p>
        <div class="filters"><span class="on">\(ja ? "朝食付き" : "Breakfast included")</span><span>\(ja ? "2万円以下" : "Under $200")</span><span>\(ja ? "無料キャンセル" : "Free cancellation")</span></div>
        \(cards)
        """
        return page(ja, title: harborBrand(ja), brand: harborBrand(ja), color: harborColor,
                    nav: ja ? ["ホテル", "ホステル", "船室", "特集"] : ["Hotels", "Hostels", "Cabins", "Deals"], body: body)
    }

    static func signIn(_ ja: Bool) -> String {
        let body = """
        <div class="center">
        <div class="key"><svg width="44" height="44" viewBox="0 0 24 24" fill="none" stroke="white" stroke-width="2" stroke-linecap="round"><circle cx="8" cy="8" r="4"/><path d="M11 11l9 9M16 16l2-2M18 18l2-2"/></svg></div>
        <h1>\(ja ? "サインインして予約を続ける" : "Sign in to finish booking")</h1>
        <p class="sub">\(ja ? "灯台イン ・ 12月18日〜20日 ・ 2名" : "Lighthouse Inn · Dec 18 – 20 · 2 guests")</p>
        <button class="btn big" style="margin-top:18px">\(ja ? "パスキーでサインイン" : "Sign in with a passkey")</button>
        <div class="or">\(ja ? "または" : "or")</div>
        <div class="field" style="text-align:left">\(ja ? "メールアドレス" : "Email address")</div>
        </div>
        """
        return page(ja, title: harborBrand(ja), brand: harborBrand(ja), color: harborColor,
                    nav: ja ? ["ホテル", "ホステル", "船室", "特集"] : ["Hotels", "Hostels", "Cabins", "Deals"], body: body)
    }

    // MARK: Product art

    private enum Art {
        static func svg(_ inner: String) -> String {
            #"<svg viewBox="0 0 160 96" xmlns="http://www.w3.org/2000/svg">\#(inner)</svg>"#
        }
        static let pasta = svg(##"<g stroke="#e0b44a" stroke-width="4" stroke-linecap="round"><path d="M40 70 L120 26"/><path d="M44 74 L124 30"/><path d="M48 78 L128 34"/><path d="M36 66 L116 22"/></g>"##)
        static let tomato = svg(##"<circle cx="80" cy="52" r="28" fill="#d8402f"/><path d="M68 28 L80 34 L92 28 L86 38 L74 38 Z" fill="#4f8a3a"/>"##)
        static let garlic = svg(##"<path d="M80 20 C100 40 108 52 104 66 C100 80 60 80 56 66 C52 52 60 40 80 20Z" fill="#f2ead8" stroke="#d8ccb0" stroke-width="2"/><path d="M80 30 L80 76" stroke="#d8ccb0" stroke-width="2"/>"##)
        static let basil = svg(##"<ellipse cx="66" cy="50" rx="18" ry="30" transform="rotate(-30 66 50)" fill="#4f9a3f"/><ellipse cx="96" cy="50" rx="18" ry="30" transform="rotate(30 96 50)" fill="#3f8a32"/><path d="M80 80 L80 40" stroke="#2f6b2c" stroke-width="3"/>"##)
        static let cheese = svg(##"<path d="M40 70 L120 70 L120 46 L56 30 Z" fill="#f4cf5a"/><circle cx="76" cy="56" r="5" fill="#e2b63e"/><circle cx="100" cy="60" r="4" fill="#e2b63e"/>"##)
        static let oil = svg(##"<rect x="66" y="34" width="28" height="48" rx="8" fill="#9bab3a"/><rect x="74" y="16" width="12" height="20" rx="3" fill="#6e7a2a"/><rect x="70" y="50" width="20" height="14" rx="2" fill="#f4f0dc"/>"##)
        static let onion = svg(##"<path d="M80 22 C104 40 110 58 100 72 C92 82 68 82 60 72 C50 58 56 40 80 22Z" fill="#c9a24e"/><path d="M80 26 C88 44 88 64 80 78" stroke="#a9822e" stroke-width="2" fill="none"/>"##)
        static let eggs = svg(##"<ellipse cx="64" cy="52" rx="16" ry="21" fill="#f6ead4"/><ellipse cx="96" cy="52" rx="16" ry="21" fill="#efdcbc"/>"##)
    }
}
#endif
